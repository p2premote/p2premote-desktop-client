"""Serve Flutter browser probes and collect results from the test VM."""
import argparse
import base64
import hashlib
import json
import struct
import threading
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


class ProbeHandler(SimpleHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def do_GET(self):
        if self.path == "/api/health":
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", "11")
            self.end_headers()
            self.wfile.write(b'{"ok":true}')
        elif self.path == "/api/events":
            key = self.headers["Sec-WebSocket-Key"]
            accept = base64.b64encode(hashlib.sha1(
                (key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()
            ).digest()).decode()
            self.send_response(101)
            self.send_header("Upgrade", "websocket")
            self.send_header("Connection", "Upgrade")
            self.send_header("Sec-WebSocket-Accept", accept)
            self.end_headers()
            header = self.rfile.read(2)
            if len(header) != 2:
                return
            length = header[1] & 127
            if length == 126:
                length = struct.unpack("!H", self.rfile.read(2))[0]
            mask = self.rfile.read(4)
            data = self.rfile.read(length)
            message = bytes(value ^ mask[index % 4] for index, value in enumerate(data))
            self.wfile.write(bytes([0x81, len(message)]) + message)
            self.wfile.flush()
            self.close_connection = True
        else:
            super().do_GET()

    def do_POST(self):
        if self.path != "/report":
            self.send_error(404)
            return
        report = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        with self.server.report_lock:
            with self.server.report_file.open("a", encoding="utf-8") as output:
                output.write(json.dumps(report, ensure_ascii=False) + "\n")
        self.send_response(204)
        self.send_header("Content-Length", "0")
        self.end_headers()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("directory")
    parser.add_argument("--port", type=int, default=48085)
    parser.add_argument("--report", required=True)
    options = parser.parse_args()
    server = ThreadingHTTPServer(("0.0.0.0", options.port),
        partial(ProbeHandler, directory=options.directory))
    server.report_lock = threading.Lock()
    server.report_file = Path(options.report)
    print(f"Serving probe on port {options.port}", flush=True)
    server.serve_forever()
