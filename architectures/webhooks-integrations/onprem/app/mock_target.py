"""Stand-in for the third-party API, for smoke-test.sh only (compose profile "mock").

    POST /events       records the call by idempotency-key; 503 while the key is in the failing set
    GET  /_stats       {"attempts": {key: n}, "deliveries": {key: n}, "body_sha256": {key: hex}, "providers": {key: p}}
    POST /_control     {"fail": [keys]} replaces the failing set
"""

import hashlib
import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOCK = threading.Lock()
STATE: dict = {"attempts": {}, "deliveries": {}, "body_sha256": {}, "providers": {}, "fail": set()}


class Target(BaseHTTPRequestHandler):
    def log_message(self, fmt: str, *args: object) -> None:
        pass

    def _send(self, status: int, body: object) -> None:
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self) -> None:  # noqa: N802
        if self.path == "/_stats":
            with LOCK:
                return self._send(200, {k: v for k, v in STATE.items() if k != "fail"})
        self._send(404, {"error": "not found"})

    def do_POST(self) -> None:  # noqa: N802
        body = self.rfile.read(int(self.headers.get("content-length") or 0))
        if self.path == "/_control":
            with LOCK:
                STATE["fail"] = set(json.loads(body or b"{}").get("fail", []))
            return self._send(200, {"fail": sorted(STATE["fail"])})
        if self.path != "/events":
            return self._send(404, {"error": "not found"})
        key = self.headers.get("idempotency-key", "")
        with LOCK:
            STATE["attempts"][key] = STATE["attempts"].get(key, 0) + 1
            if key in STATE["fail"]:
                return self._send(503, {"error": "temporarily unavailable"})
            STATE["deliveries"][key] = STATE["deliveries"].get(key, 0) + 1
            STATE["body_sha256"][key] = hashlib.sha256(body).hexdigest()
            STATE["providers"][key] = self.headers.get("webhook-provider", "")
        self._send(200, {"status": "ok"})


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 8081), Target).serve_forever()
