"""Contact form for the single-host deployment: a small HTTP service behind Caddy on /api/*.

GET  /api/challenge  → a signed proof-of-work challenge for the form widget
POST /api/contact    → validates, checks the solved challenge and stores the submission as a JSON file
GET  /healthz        → liveness for Docker

Standard library only. The HMAC key is a Docker secret read at start; submissions are files created with
O_EXCL in a volume, so a replayed challenge gets 409, and files older than the retention are deleted hourly.
Caddy replaces any X-Forwarded-For a client sends, so its first value is the client address.
"""

import json
import os
import threading
import time
from collections import defaultdict, deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import form

KEY = Path(os.environ.get("HMAC_KEY_FILE", "/run/secrets/form_hmac_key")).read_bytes().strip()
SUBMISSIONS = Path(os.environ.get("SUBMISSIONS_DIR", "/data/submissions"))
MAX_NUMBER = int(os.environ.get("CHALLENGE_MAX_NUMBER", "100000"))
ALLOWED_ORIGINS = {o for o in os.environ.get("ALLOWED_ORIGINS", "").split(",") if o}
RATE_LIMIT = int(os.environ.get("FORM_RATE_LIMIT_PER_MINUTE", "20"))
RETENTION_DAYS = int(os.environ.get("SUBMISSION_RETENTION_DAYS", "90"))

_hits: dict[str, deque] = defaultdict(deque)
_hits_lock = threading.Lock()


def _log(message: str, **fields: object) -> None:
    print(json.dumps({"time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "message": message, **fields}), flush=True)


def _allowed(client: str) -> bool:
    """Per-IP sliding window: the same limit the cloud stacks enforce in their WAF."""
    now = time.monotonic()
    with _hits_lock:
        hits = _hits[client]
        while hits and now - hits[0] > 60:
            hits.popleft()
        if len(hits) >= RATE_LIMIT:
            return False
        hits.append(now)
        return True


def _expire_forever() -> None:
    while True:
        cutoff = time.time() - RETENTION_DAYS * 86400
        for path in SUBMISSIONS.glob("*.json"):
            if path.stat().st_mtime < cutoff:
                path.unlink(missing_ok=True)
        time.sleep(3600)


class Handler(BaseHTTPRequestHandler):
    server_version = "forms"
    sys_version = ""

    def _send(self, status: int, body: object) -> None:
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("content-type", "application/json")
        self.send_header("cache-control", "no-store")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _client(self) -> str:
        return (self.headers.get("x-forwarded-for") or self.client_address[0]).split(",")[0].strip()

    def do_GET(self) -> None:
        path = self.path.split("?")[0].rstrip("/")
        if path == "/healthz":
            return self._send(200, {"ok": True})
        if path == "/api/challenge":
            if not _allowed(self._client()):
                return self._send(429, {"error": "too many requests"})
            return self._send(200, form.new_challenge(KEY, MAX_NUMBER))
        return self._send(404, {"error": "not found"})

    def do_POST(self) -> None:
        if self.path.split("?")[0].rstrip("/") != "/api/contact":
            return self._send(404, {"error": "not found"})
        if not _allowed(self._client()):
            return self._send(429, {"error": "too many requests"})
        if ALLOWED_ORIGINS and self.headers.get("origin") not in ALLOWED_ORIGINS:
            return self._send(403, {"error": "origin not allowed"})
        length = int(self.headers.get("content-length") or 0)
        if length > form.MAX_BODY_BYTES:
            return self._send(413, {"error": "form too large"})
        try:
            result = form.submission(KEY, self.rfile.read(length), self.headers.get("content-type"))
            if result is None:
                _log("honeypot filled, dropped", client=self._client())
                return self._send(202, {"ok": True})
            name, fields = result
            fd = os.open(SUBMISSIONS / name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o640)
            with os.fdopen(fd, "wb") as out:
                out.write(form.record(fields, self.headers.get("user-agent")))
        except form.Rejected as rejected:
            return self._send(rejected.status, {"error": rejected.message})
        except FileExistsError:
            return self._send(409, {"error": "this form was already sent"})
        _log("submission stored", file=name)
        return self._send(202, {"ok": True})

    def log_message(self, fmt: str, *args: object) -> None:
        _log("request", client=self._client(), line=fmt % args)


if __name__ == "__main__":
    SUBMISSIONS.mkdir(parents=True, exist_ok=True)
    threading.Thread(target=_expire_forever, daemon=True).start()
    _log("listening", port=8080)
    ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
