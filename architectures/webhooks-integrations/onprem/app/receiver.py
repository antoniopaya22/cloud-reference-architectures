"""Webhook receiver: verify, store raw, answer 2xx. No business logic.

    POST /webhooks/<provider>    Standard Webhooks headers: webhook-id, webhook-timestamp, webhook-signature
    GET  /healthz                 for the container healthcheck (Caddy does not route it)

The signature is HMAC-SHA256 over "<webhook-id>.<webhook-timestamp>.<raw body bytes>" with the provider's signing
secret, sent as space-separated "v1,<base64>" entries. The secret file of each provider may hold several secrets
separated by whitespace: the first is current, the others are still accepted while a rotation is in progress.

The inbox row *is* the queue entry: one INSERT stores the raw event and enqueues it, so there is no gap between
inbox and queue. UNIQUE (provider, event_id) turns a redelivery into a no-op (200 "duplicate").
"""

import base64
import binascii
import hashlib
import hmac
import json
import os
import pathlib
import re
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import psycopg

from common import Pool, env_int, log

PROVIDER = re.compile(r"^[a-z][a-z0-9-]{1,30}$")
EVENT_ID = re.compile(r"^[\x21-\x7e]{1,256}$")  # printable ASCII, no spaces
PROVIDERS = {p for p in re.split(r"[\s,]+", os.environ.get("WEBHOOK_PROVIDERS", "")) if p}
SECRETS_DIR = pathlib.Path(os.environ.get("SIGNING_SECRETS_DIR", "/run/secrets/signing"))
TOLERANCE = env_int("SIGNATURE_TOLERANCE_SECONDS", 300)
MAX_BODY = env_int("MAX_BODY_BYTES", 262144)
RETENTION_DAYS = env_int("INBOX_RETENTION_DAYS", 7)

POOL = Pool(env_int("DB_POOL_SIZE", 10))

INSERT = """
INSERT INTO inbox (provider, event_id, content_type, body, expires_at)
VALUES (%s, %s, %s, %s, now() + make_interval(days => %s))
ON CONFLICT (provider, event_id) DO NOTHING
RETURNING id
"""


class SigningSecrets:
    """Reads <SECRETS_DIR>/<provider> and re-reads it when the file changes: rotation needs no restart."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._cache: dict[str, tuple[tuple[int, int], list[bytes]]] = {}

    @staticmethod
    def _key(secret: str) -> bytes:
        if secret.startswith("whsec_"):  # Standard Webhooks format: base64 after the prefix
            return base64.b64decode(secret[len("whsec_"):])
        return secret.encode()

    def keys(self, provider: str) -> list[bytes]:
        path = SECRETS_DIR / provider
        st = path.stat()
        stamp = (st.st_mtime_ns, st.st_size)
        with self._lock:
            cached = self._cache.get(provider)
            if cached and cached[0] == stamp:
                return cached[1]
            keys = [self._key(s) for s in path.read_text().split()]
            if not keys:
                raise ValueError(f"signing secret file for {provider} is empty")
            self._cache[provider] = (stamp, keys)
            return keys


SECRETS = SigningSecrets()


def verify(keys: list[bytes], msg_id: str, timestamp: str, body: bytes, header: str, now: float) -> str | None:
    """None if valid, else the reason. Constant-time comparison; the timestamp window stops replays."""
    if not timestamp.isdigit():
        return "invalid timestamp"
    if abs(now - int(timestamp)) > TOLERANCE:
        return "timestamp outside the allowed window"
    signed = f"{msg_id}.{timestamp}.".encode() + body
    expected = [base64.b64encode(hmac.new(k, signed, hashlib.sha256).digest()) for k in keys]
    for entry in header.split():
        version, _, signature = entry.partition(",")
        if version != "v1":
            continue
        candidate = signature.encode()
        if any(hmac.compare_digest(candidate, e) for e in expected):
            return None
    return "no valid signature"


class Receiver(BaseHTTPRequestHandler):
    server_version = "webhooks"
    sys_version = ""

    def _send(self, status: int, body: dict) -> None:
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, fmt: str, *args: object) -> None:  # access log without query strings or bodies
        pass

    def do_GET(self) -> None:  # noqa: N802
        if self.path != "/healthz":
            return self._send(404, {"error": "not found"})
        try:
            with POOL.connection() as conn:
                conn.execute("SELECT 1")
            for provider in PROVIDERS:
                SECRETS.keys(provider)
        except Exception as err:  # noqa: BLE001
            log("unhealthy", error=repr(err))
            return self._send(503, {"status": "unhealthy"})
        self._send(200, {"status": "ok"})

    def do_POST(self) -> None:  # noqa: N802
        parts = self.path.split("?", 1)[0].strip("/").split("/")
        if len(parts) != 2 or parts[0] != "webhooks" or parts[1] not in PROVIDERS:
            return self._send(404, {"error": "unknown provider"})
        provider = parts[1]

        length = self.headers.get("content-length")
        if length is None or not length.isdigit():
            return self._send(411, {"error": "content-length required"})
        if int(length) > MAX_BODY:
            self.close_connection = True
            return self._send(413, {"error": f"body larger than {MAX_BODY} bytes"})
        body = self.rfile.read(int(length))  # the untouched bytes: the HMAC is computed over these

        msg_id = self.headers.get("webhook-id", "")
        timestamp = self.headers.get("webhook-timestamp", "")
        signature = self.headers.get("webhook-signature", "")
        if not (EVENT_ID.match(msg_id) and timestamp and signature):
            return self._send(401, {"error": "missing webhook-id, webhook-timestamp or webhook-signature"})
        try:
            reason = verify(SECRETS.keys(provider), msg_id, timestamp, body, signature, time.time())
        except (OSError, ValueError, binascii.Error) as err:
            log("signing secret unavailable", provider=provider, error=repr(err))
            return self._send(500, {"error": "signing secret unavailable"})
        if reason:
            log("webhook rejected", provider=provider, event_id=msg_id, reason=reason)
            return self._send(401, {"error": reason})

        try:
            with POOL.connection() as conn:
                row = conn.execute(
                    INSERT, (provider, msg_id, self.headers.get("content-type"), body, RETENTION_DAYS),
                ).fetchone()
        except psycopg.Error as err:
            log("store failed", provider=provider, event_id=msg_id, error=type(err).__name__)
            return self._send(500, {"error": "could not store the event, retry later"})

        if row is None:
            log("webhook duplicate", provider=provider, event_id=msg_id)
            return self._send(200, {"status": "duplicate"})
        log("webhook accepted", provider=provider, event_id=msg_id, inbox_id=row[0])
        self._send(202, {"status": "accepted"})


def main() -> None:
    bad = [p for p in PROVIDERS if not PROVIDER.match(p)]
    if not PROVIDERS or bad:
        raise SystemExit(f"WEBHOOK_PROVIDERS must list providers matching {PROVIDER.pattern}; invalid: {bad}")
    for provider in PROVIDERS:
        SECRETS.keys(provider)  # fail at start, not at the first webhook, if a secret file is missing
    port = env_int("PORT", 8080)
    log("receiver listening", port=port, providers=sorted(PROVIDERS))
    ThreadingHTTPServer(("0.0.0.0", port), Receiver).serve_forever()


if __name__ == "__main__":
    main()
