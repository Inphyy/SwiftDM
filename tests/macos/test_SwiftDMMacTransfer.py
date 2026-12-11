import base64
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import plistlib
import socketserver
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import uuid


class DownloadHandler(BaseHTTPRequestHandler):
    payload = bytes(range(256)) * 1024
    large_payload = hashlib.shake_256(b"SwiftDM segmented fixture").digest(6 * 1024 * 1024)
    requests = {}
    segment_requests = {}
    user_agents = []
    sparse_offset = (4 << 30) + 4096
    bottleneck_next = 0
    lock = threading.Lock()

    def log_message(self, *_args):
        pass

    def do_GET(self):
        if self.path == "/sparse-final":
            self.serve_sparse_tail()
            return
        if self.path.startswith("/segments-"):
            self.serve_segmented_file()
            return
        if self.path.startswith("/queue-"):
            self.serve_queued_file()
            return
        if self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/file")
            self.end_headers()
            return
        if self.path not in ("/file", "/empty", "/unknown", "/truncated", "/slow", "/direct.txt", "/direct/"):
            self.send_error(404)
            return

        payload = b"" if self.path == "/empty" else self.payload
        with self.lock:
            self.user_agents.append(self.headers.get("User-Agent"))
        self.send_response(200)
        if self.path != "/unknown":
            declared = len(payload) + (512 if self.path == "/truncated" else 0)
            self.send_header("Content-Length", str(declared))
        self.end_headers()
        try:
            if self.path == "/slow":
                self.wfile.write(payload[:32768])
                self.wfile.flush()
                time.sleep(3)
                self.wfile.write(payload[32768:])
            else:
                self.wfile.write(payload)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def serve_segmented_file(self):
        header = self.headers.get("Range")
        tagged = self.headers.get("If-Range") == '"large-v1"'
        with self.lock:
            requests = self.segment_requests.setdefault(self.path, [])
            requests.append((header, tagged, self.client_address[1]))
        total = len(self.large_payload)
        begin, end = 0, total
        if header and tagged and self.path != "/segments-fallback":
            first, last = header.removeprefix("bytes=").split("-")
            begin = int(first)
            end = int(last) + 1 if last else total
            if not 0 <= begin < end <= total:
                self.send_error(416)
                return
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {begin}-{end - 1}/{total}")
        else:
            self.send_response(200)
        self.send_header("ETag", '"large-v1"')
        self.send_header("Content-Length", str(end - begin))
        self.end_headers()
        # Keep the first request slow so completed requests have a tail to steal.
        delay = 0.026 if begin == 0 else 0.002
        if self.path == "/segments-resume":
            delay = 0.018 if begin == 0 else 0.006
        try:
            for cursor in range(begin, end, 32768):
                chunk = self.large_payload[cursor:min(end, cursor + 32768)]
                if self.path == "/segments-bottleneck":
                    with self.lock:
                        now = time.monotonic()
                        delay = max(0, DownloadHandler.bottleneck_next - now)
                        DownloadHandler.bottleneck_next = now + delay + len(chunk) / (1024 * 1024)
                time.sleep(delay)
                self.wfile.write(chunk)
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass

    def serve_sparse_tail(self):
        begin = self.sparse_offset
        total = begin + len(self.payload)
        if self.headers.get("Range") != f"bytes={begin}-" or self.headers.get("If-Range") != '"sparse-v1"':
            self.send_error(400, "Unexpected large-file offset")
            return
        self.send_response(206)
        self.send_header("ETag", '"sparse-v1"')
        self.send_header("Content-Range", f"bytes {begin}-{total - 1}/{total}")
        self.send_header("Content-Length", str(len(self.payload)))
        self.end_headers()
        self.wfile.write(self.payload)

    def serve_queued_file(self):
        byte_range = self.headers.get("Range")
        validator = self.headers.get("If-Range")
        with self.lock:
            requests = self.requests.setdefault(self.path, [])
            requests.append((byte_range, validator))
            attempt = len(requests)
        if self.path == "/queue-retry" and attempt == 1:
            self.send_response(503)
            self.send_header("Retry-After", "1")
            self.end_headers()
            return
        if self.path == "/queue-unsatisfiable" and byte_range:
            self.send_response(416)
            self.send_header("Content-Range", f"bytes */{len(self.payload)}")
            self.end_headers()
            return
        tag = '"v1"'
        body = self.payload
        if self.path == "/queue-changed" and attempt > 1:
            tag = '"v2"'
            body = self.payload[::-1]
        partial = byte_range is not None and tag == validator
        if partial:
            offset = int(byte_range.removeprefix("bytes=").removesuffix("-"))
            last = len(body) - 1
            content_range = f"bytes {offset}-{last}/{len(body)}"
            if self.path == "/queue-invalid-range":
                content_range = f"bytes {offset}/{last}-{len(body)}"
            self.send_response(206)
            self.send_header("Content-Range", content_range)
            body = body[offset:]
        else:
            self.send_response(200)
        if self.path != "/queue-no-validator":
            self.send_header("ETag", tag)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            if attempt == 1 and self.path not in ("/queue-retry", "/queue-hash-mismatch"):
                self.wfile.write(body[:32768])
                self.wfile.flush()
                if self.path == "/queue-crash":
                    time.sleep(2.3)
                    self.wfile.write(body[32768:65536])
                    self.wfile.flush()
                    body = body[65536:]
                else:
                    body = body[32768:]
                time.sleep(3)
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass


class FixtureProxy(socketserver.StreamRequestHandler):
    authorized_modes = []
    lock = threading.Lock()

    def read_headers(self):
        headers = {}
        while line := self.rfile.readline().rstrip(b"\r\n"):
            key, _, value = line.partition(b":")
            headers[key.lower()] = value.strip()
        return headers

    def handle(self):
        self.request.settimeout(8)
        if bytes(self.rfile.peek(1)[:1]) == b"\x05":
            self.serve_socks5()
        else:
            self.serve_http()

    def serve_http(self):
        request = self.rfile.readline()
        if not request.startswith(b"CONNECT swiftdm.test:80 "):
            return
        headers = self.read_headers()
        expected = b"Basic " + base64.b64encode(b"test-only-user:test-only-password")
        if headers.get(b"proxy-authorization") != expected:
            self.wfile.write(b'HTTP/1.1 407 Proxy Authentication Required\r\n'
                             b'Proxy-Authenticate: Basic realm="SwiftDM test"\r\n'
                             b'Content-Length: 0\r\nConnection: close\r\n\r\n')
            return
        self.wfile.write(b"HTTP/1.1 200 Connection Established\r\n\r\n")
        self.serve_fixture(2)

    def serve_socks5(self):
        version, methods = self.rfile.read(2)
        assert version == 5 and b"\x02" in self.rfile.read(methods)
        self.wfile.write(b"\x05\x02")
        version, length = self.rfile.read(2)
        assert version == 1 and self.rfile.read(length) == b"test-only-user"
        length = self.rfile.read(1)[0]
        assert self.rfile.read(length) == b"test-only-password"
        self.wfile.write(b"\x01\x00")
        assert self.rfile.read(4) == b"\x05\x01\x00\x03"
        assert self.rfile.read(self.rfile.read(1)[0]) == b"swiftdm.test"
        assert self.rfile.read(2) == b"\x00\x50"
        self.wfile.write(b"\x05\x00\x00\x01\x7f\x00\x00\x01\x00\x50")
        self.serve_fixture(3)

    def serve_fixture(self, mode):
        assert self.rfile.readline().startswith(b"GET /fixture ")
        self.read_headers()
        with self.lock:
            self.authorized_modes.append(mode)
        payload = DownloadHandler.payload
        self.wfile.write(f"HTTP/1.1 200 OK\r\nContent-Length: {len(payload)}\r\nConnection: close\r\n\r\n".encode())
        self.wfile.write(payload)


class MacTransferTests:
    def __init__(self, driver):
        self.driver = driver

    def run(self):
        with tempfile.TemporaryDirectory(prefix="swiftdm-transfer-") as root:
            directory = Path(root)
            address = ("127.0.0.1", 0)
            with ThreadingHTTPServer(address, DownloadHandler) as http, ThreadingHTTPServer(address, DownloadHandler) as https:
                self.configure_tls(https, directory)
                for server in (http, https):
                    threading.Thread(target=server.serve_forever, daemon=True).start()
                try:
                    self.check_transfers(directory, http.server_port, https.server_port)
                    self.check_queue(directory, http.server_port)
                    self.check_segmentation(directory, http.server_port)
                    self.check_bandwidth(directory, http.server_port)
                    self.check_proxy(directory)
                    self.check_large_offset(directory, http.server_port)
                finally:
                    for server in (http, https):
                        server.shutdown()

    def configure_tls(self, server, directory):
        certificate = directory / "certificate.pem"
        private_key = directory / "key.pem"
        subprocess.run(
            ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
             "-keyout", str(private_key), "-out", str(certificate), "-days", "1",
             "-subj", "/CN=localhost"],
            check=True, capture_output=True, timeout=10,
        )
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(certificate, private_key)
        server.socket = context.wrap_socket(server.socket, server_side=True)

    def check_transfers(self, directory, http_port, https_port):
        base = f"http://127.0.0.1:{http_port}"
        for route, name in (("file", "中文文件.bin"), ("redirect", "redirect.bin"),
                            ("unknown", "unknown.bin"), ("empty", "empty.bin")):
            destination = directory / name
            self.transfer(f"{base}/{route}", destination, 0)
            expected = b"" if route == "empty" else DownloadHandler.payload
            assert hashlib.sha256(destination.read_bytes()).digest() == hashlib.sha256(expected).digest(), name

        for route in ("missing", "truncated"):
            destination = directory / f"{route}.bin"
            self.transfer(f"{base}/{route}", destination, 1)
            assert not destination.exists(), route

        cancelled = directory / "cancelled.bin"
        self.transfer(f"{base}/slow", cancelled, 2, "cancel")
        assert not cancelled.exists()

        occupied = directory / "existing.bin"
        occupied.write_bytes(b"existing file")
        self.transfer(f"{base}/file", occupied, 1)
        assert occupied.read_bytes() == b"existing file"

        symlink = directory / "symlink.bin"
        symlink.symlink_to(occupied)
        self.transfer(f"{base}/file", symlink, 1)
        assert symlink.is_symlink() and occupied.read_bytes() == b"existing file"

        destination = directory / "untrusted.bin"
        self.transfer(f"https://127.0.0.1:{https_port}/file", destination, 1)
        assert not destination.exists()

    def transfer(self, url, destination, expected, *options):
        result = subprocess.run([self.driver, url, str(destination), *options],
                                capture_output=True, timeout=12)
        assert result.returncode == expected, result
        assert not list(destination.parent.glob(".SwiftDM-*.part")), destination

    def check_queue(self, directory, port):
        base = f"http://127.0.0.1:{port}"
        for route in ("resume", "changed", "unsatisfiable", "invalid-range", "no-validator", "replaced"):
            scenario = directory / route
            scenario.mkdir()
            destination = scenario / "output.bin"
            history = scenario / "history"
            path = f"/queue-{route}"
            payload = DownloadHandler.payload
            expected = payload[::-1] if route == "changed" else payload
            digest = hashlib.sha256(expected).hexdigest()
            self.run_queue(f"{base}{path}", destination, "queue-pause", history, digest, 4)
            parts = list(scenario.glob(".SwiftDM-*.part"))
            checkpoints = list(history.glob("*.checkpoint"))
            assert len(parts) == len(checkpoints) == 1 and not destination.exists(), route
            offset = plistlib.loads(checkpoints[0].read_bytes())["bytes"]
            assert 0 < offset <= 32768 and parts[0].stat().st_size == offset, route
            if route == "replaced":
                unrelated = scenario / "unrelated"
                unrelated.write_bytes(b"x" * offset)
                unrelated.replace(parts[0])
            self.run_queue(f"{base}{path}", destination, "queue-resume", history, digest, 0)
            assert destination.read_bytes() == expected, route
            assert not parts[0].exists() and not checkpoints[0].exists(), route
            with DownloadHandler.lock:
                requests = list(DownloadHandler.requests[path])
            continued = (None, None) if route in ("no-validator", "replaced") else (f"bytes={offset}-", '"v1"')
            expected_requests = [(None, None), continued]
            if route in ("unsatisfiable", "invalid-range"):
                expected_requests.append((None, None))
            assert requests == expected_requests, (route, requests, expected_requests)

        payload = DownloadHandler.payload
        destination = directory / "retry.bin"
        history = directory / "retry-history"
        self.run_queue(f"{base}/queue-retry", destination, "queue-batch", history,
                       hashlib.sha256(payload).hexdigest(), 0)
        assert destination.read_bytes() == Path(f"{destination}.second").read_bytes() == payload
        assert len(list(history.glob("*.plist"))) == 1
        assert not list(history.glob("*.checkpoint"))
        with DownloadHandler.lock:
            assert len(DownloadHandler.requests["/queue-retry"]) == 3

        destination = directory / "mismatch.bin"
        self.run_queue(f"{base}/queue-hash-mismatch", destination, "queue-pause", directory / "mismatch-history",
                       "0" * 64, 1)
        assert not destination.exists() and not list(directory.glob(".SwiftDM-*.part"))
        self.check_crash_recovery(directory, base, payload)
        self.check_replacement(directory, base, payload)
        self.check_direct_downloads(directory, base, payload)

    def check_direct_downloads(self, directory, base, payload):
        digest = hashlib.sha256(payload).hexdigest()
        default_directory = directory / "automatic-downloads"
        self.run_queue(f"{base}/direct/", default_directory, "queue-direct", directory / "direct-history", digest, 0)
        assert (default_directory / "download").read_bytes() == payload
        assert (default_directory / "download (1)").read_bytes() == payload

        documents = default_directory / "文档"
        documents.mkdir()
        existing = documents / "direct.txt"
        existing.write_bytes(b"existing file")
        link = documents / "direct (1).txt"
        link.symlink_to(documents / "missing.txt")
        self.run_queue(f"{base}/direct.txt", default_directory, "queue-direct", directory / "category-history", digest,
                       0, SDM_TEST_CATEGORIES=1)
        assert existing.read_bytes() == b"existing file"
        assert link.is_symlink() and not link.exists()
        assert (documents / "direct (2).txt").read_bytes() == payload
        assert (documents / "direct (3).txt").read_bytes() == payload

    def check_crash_recovery(self, directory, base, payload):
        destination = directory / "interrupted.bin"
        history = directory / "interrupted-history"
        path = "/queue-crash"
        digest = hashlib.sha256(payload).hexdigest()
        command = [self.driver, f"{base}{path}", str(destination), "queue-crash", str(history), digest]
        with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
            try:
                deadline = time.monotonic() + 8
                while process.poll() is None and time.monotonic() < deadline:
                    checkpoints = list(history.glob("*.checkpoint"))
                    if checkpoints:
                        break
                    time.sleep(0.03)
                else:
                    raise AssertionError("No checkpoint was saved during the transfer")
                offset = plistlib.loads(checkpoints[0].read_bytes())["bytes"]
                assert 0 < offset < len(payload)
            finally:
                if process.poll() is None:
                    process.kill()
                process.communicate(timeout=5)
        assert not destination.exists()
        self.run_queue(f"{base}{path}", destination, "queue-resume", history, digest, 0)
        assert destination.read_bytes() == payload
        with DownloadHandler.lock:
            assert DownloadHandler.requests[path] == [(None, None), (f"bytes={offset}-", '"v1"')]

    def check_segmentation(self, directory, port):
        base = f"http://127.0.0.1:{port}"
        payload = DownloadHandler.large_payload
        digest = hashlib.sha256(payload).hexdigest()
        times = {}
        for label, mode, maximum in (("single", 0, 1), ("fixed-four", 1, 4), ("adaptive", 2, 8)):
            destination = directory / f"{label}.bin"
            path = f"/segments-{label}"
            started = time.monotonic()
            self.run_queue(f"{base}{path}", destination, "queue-run", directory / label, digest, 0,
                           SDM_TEST_MODE=mode, SDM_TEST_CONNECTIONS=maximum)
            times[label] = time.monotonic() - started
            assert destination.read_bytes() == payload
            with DownloadHandler.lock:
                seen = list(DownloadHandler.segment_requests[path])
            if mode:
                assert len(seen) >= 2 and any(header and tag for header, tag, _ in seen), seen
            else:
                assert len(seen) == 1 and seen[0][0] is None, seen
            print(f"{label}: {times[label]:.2f}s, {len(seen)} requests, "
                  f"{len({socket for _, _, socket in seen})} TCP connections", flush=True)

        path = "/segments-tail"
        destination = directory / "tail.bin"
        self.run_queue(f"{base}{path}", destination, "queue-run", directory / "tail", digest, 0,
                       SDM_TEST_MODE=1, SDM_TEST_CONNECTIONS=2)
        assert destination.read_bytes() == payload
        with DownloadHandler.lock:
            starts = [int(header[6:].split("-")[0]) for header, _, _ in DownloadHandler.segment_requests[path]
                      if header and header != "bytes=0-0"]
        assert any(start < starts[0] for start in starts[1:]), starts

        destination = directory / "bottleneck.bin"
        started = time.monotonic()
        self.run_queue(f"{base}/segments-bottleneck", destination, "queue-run", directory / "bottleneck",
                       digest, 0, SDM_TEST_MODE=2, SDM_TEST_CONNECTIONS=8)
        elapsed = time.monotonic() - started
        assert destination.read_bytes() == payload and elapsed >= 5.7, elapsed
        with DownloadHandler.lock:
            assert len(DownloadHandler.segment_requests["/segments-bottleneck"]) > 2
        print(f"shared server cap: {elapsed:.2f}s, {len(payload) / elapsed / 1024:.0f} KiB/s", flush=True)

        for path in ("/segments-fallback", "/segments-resume"):
            history = directory / path.removeprefix("/")
            destination = directory / f"{path[1:]}.bin"
            if path.endswith("resume"):
                self.run_queue(f"{base}{path}", destination, "queue-pause-segments", history, digest, 4,
                               SDM_TEST_MODE=1, SDM_TEST_CONNECTIONS=4)
                checkpoint = plistlib.loads(next(history.glob("*.checkpoint")).read_bytes())
                assert checkpoint["version"] == 2 and len(checkpoint["ranges"]) > 1, checkpoint
            self.run_queue(f"{base}{path}", destination, "queue-resume" if path.endswith("resume") else "queue-run",
                           history, digest, 0, SDM_TEST_MODE=1, SDM_TEST_CONNECTIONS=4)
            assert destination.read_bytes() == payload
            if path.endswith("fallback"):
                with DownloadHandler.lock:
                    seen = DownloadHandler.segment_requests[path]
                    assert [header for header, _, _ in seen] == [None, "bytes=0-0"], seen
        self.check_segmented_crash(directory, base, digest)

    def check_segmented_crash(self, directory, base, digest):
        destination = directory / "segmented-crash.bin"
        history = directory / "segmented-crash"
        url = f"{base}/segments-crash"
        command = [self.driver, url, str(destination), "queue-crash", str(history), digest]
        environment = {
            **os.environ, "SDM_TEST_MODE": "1", "SDM_TEST_CONNECTIONS": "4", "SDM_TEST_TASK_KBPS": "1200",
        }
        with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=environment) as process:
            try:
                deadline = time.monotonic() + 10
                while process.poll() is None and time.monotonic() < deadline:
                    checkpoint = next(history.glob("*.checkpoint"), None)
                    if checkpoint and len(plistlib.loads(checkpoint.read_bytes()).get("ranges", [])) > 1:
                        break
                    time.sleep(0.03)
                else:
                    raise AssertionError("No sparse checkpoint was saved before the simulated crash")
            finally:
                if process.poll() is None:
                    process.kill()
                process.communicate(timeout=5)
        assert not destination.exists()
        self.run_queue(url, destination, "queue-resume", history, digest, 0,
                       SDM_TEST_MODE=1, SDM_TEST_CONNECTIONS=4)
        assert destination.read_bytes() == DownloadHandler.large_payload

    def check_bandwidth(self, directory, port):
        url = f"http://127.0.0.1:{port}/file"
        payload = DownloadHandler.payload
        digest = hashlib.sha256(payload).hexdigest()
        destination = directory / "limited.bin"
        started = time.monotonic()
        self.run_queue(url, destination, "queue-run", directory / "limited", digest, 0,
                       SDM_TEST_TASK_KBPS=96, SDM_TEST_USER_AGENT="SwiftDM-Integration")
        assert time.monotonic() - started >= 2.5
        assert destination.read_bytes() == payload
        with DownloadHandler.lock:
            assert "SwiftDM-Integration" in DownloadHandler.user_agents
        destination = directory / "shared.bin"
        started = time.monotonic()
        self.run_queue(url, destination, "queue-parallel", directory / "shared", digest, 0, SDM_TEST_GLOBAL_KBPS=128)
        assert time.monotonic() - started >= 3.8
        assert destination.read_bytes() == Path(f"{destination}.second").read_bytes() == payload

    def check_replacement(self, directory, base, payload):
        for suffix, digest in (("restart", ""), ("verify", hashlib.sha256(payload).hexdigest())):
            history = directory / f"replacement-{suffix}"
            destination = directory / f"replacement-{suffix}.bin"
            self.run_queue(f"{base}/queue-replace-old-{suffix}", destination, "queue-pause", history, digest, 4)
            path = f"/queue-replace-new-{suffix}"
            self.run_queue(f"{base}{path}", destination, "queue-replace", history, digest, 0)
            assert destination.read_bytes() == payload
            with DownloadHandler.lock:
                assert bool(DownloadHandler.requests[path][0][0]) == bool(digest)

    def check_proxy(self, directory):
        class FixtureServer(socketserver.ThreadingTCPServer):
            daemon_threads = True

        with FixtureServer(("127.0.0.1", 0), FixtureProxy) as proxy:
            threading.Thread(target=proxy.serve_forever, daemon=True).start()
            try:
                for mode in (2, 3):
                    destination = directory / f"proxy-{mode}.bin"
                    result = subprocess.run(
                        [self.driver, "http://swiftdm.test/fixture", str(destination), "proxy"],
                        capture_output=True, timeout=12,
                        env={**os.environ, "SDM_TEST_PROXY_MODE": str(mode), "SDM_TEST_PROXY_PORT": str(proxy.server_address[1])},
                    )
                    assert result.returncode == 0, result
                    assert destination.read_bytes() == DownloadHandler.payload
                assert FixtureProxy.authorized_modes == [2, 3], FixtureProxy.authorized_modes
            finally:
                proxy.shutdown()

    def check_large_offset(self, directory, port):
        scenario = directory / "sparse"
        history = scenario / "history"
        history.mkdir(parents=True)
        identifier = str(uuid.uuid4()).upper()
        destination = scenario / "large.bin"
        partial = scenario / f".SwiftDM-{identifier}.part"
        offset = DownloadHandler.sparse_offset
        payload = DownloadHandler.payload
        url = f"http://127.0.0.1:{port}/sparse-final"
        with partial.open("wb") as output:
            output.truncate(offset)
        status = partial.stat()
        zeros = bytes(1024 * 1024)
        digest = hashlib.sha256()
        for _ in range(offset // len(zeros)):
            digest.update(zeros)
        digest.update(zeros[:offset % len(zeros)])
        digest.update(payload)
        checksum = digest.hexdigest()
        (history / f"{identifier}.plist").write_bytes(plistlib.dumps({
            "version": 1, "id": identifier, "source": url, "destination": str(destination),
            "state": 7, "received": offset, "total": offset + len(payload), "sha256": checksum,
        }))
        (history / f"{identifier}.checkpoint").write_bytes(plistlib.dumps({
            "version": 1, "bytes": offset, "total": offset + len(payload),
            "device": status.st_dev, "inode": status.st_ino, "resource": url, "etag": '"sparse-v1"',
        }))
        self.run_queue(url, destination, "queue-resume", history, checksum, 0)
        with destination.open("rb") as output:
            output.seek(offset)
            assert output.read() == payload
        assert destination.stat().st_size == offset + len(payload)

    def run_queue(self, url, destination, mode, history, digest, expected, **settings):
        result = subprocess.run([self.driver, url, str(destination), mode, str(history), digest],
                                capture_output=True, timeout=20,
                                env={**os.environ, **{key: str(value) for key, value in settings.items()}})
        assert result.returncode == expected, result


if __name__ == "__main__":
    MacTransferTests(sys.argv[1]).run()
