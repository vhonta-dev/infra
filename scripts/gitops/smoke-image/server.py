"""Disposable readiness and incremental event stream for delivery exercises."""

import os
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        # Do not log request URLs or headers.
        pass

    def do_GET(self):
        if self.path == "/healthz":
            status = 503 if os.environ.get("FAIL_READY") == "1" else 200
            body = b"unhealthy\n" if status == 503 else b"healthy\n"
        elif self.path == "/events":
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.end_headers()
            try:
                for event in range(3):
                    self.wfile.write(f"data: event-{event}\n\n".encode())
                    self.wfile.flush()
                    time.sleep(1)
            except (BrokenPipeError, ConnectionResetError):
                pass
            return
        elif self.path == "/":
            status, body = 200, b"gitops-validation\n"
        else:
            status, body = 404, b"not found\n"
        self.send_response(status)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
