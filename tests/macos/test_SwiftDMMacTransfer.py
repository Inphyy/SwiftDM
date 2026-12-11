import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import plistlib
import ssl
import subprocess
import sys
import tempfile
import threading
import time


class DownloadHandler(BaseHTTPRequestHandler):
    payload = bytes(range(256)) * 1024
    requests = {}
    lock = threading.Lock()

    def log_message(self, *_args):
        pass

    def do_GET(self):
        if self.path.startswith("/queue-"):
            self.serve_queued_file()
            return
        if self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/file")
            self.end_headers()
            return
        if self.path not in ("/file", "/empty", "/unknown", "/truncated", "/slow"):
            self.send_error(404)
            return

        payload = b"" if self.path == "/empty" else self.payload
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

    def run_queue(self, url, destination, mode, history, digest, expected):
        result = subprocess.run([self.driver, url, str(destination), mode, str(history), digest],
                                capture_output=True, timeout=12)
        assert result.returncode == expected, result


if __name__ == "__main__":
    MacTransferTests(sys.argv[1]).run()
