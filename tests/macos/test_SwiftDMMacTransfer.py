import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import ssl
import subprocess
import sys
import tempfile
import threading
import time


class DownloadHandler(BaseHTTPRequestHandler):
    payload = bytes(range(256)) * 1024

    def log_message(self, *_args):
        pass

    def do_GET(self):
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


if __name__ == "__main__":
    MacTransferTests(sys.argv[1]).run()
