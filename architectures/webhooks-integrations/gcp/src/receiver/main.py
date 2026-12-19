"""Webhook receiver on Cloud Run: verify the signature, store the raw event, enqueue a reference, answer 2xx.

No business logic here, so the answer takes milliseconds and the provider never times out and retries.
Signatures follow Standard Webhooks (webhook-id, webhook-timestamp, webhook-signature: "v1,<base64>"), computed
over the untouched body bytes. Logs carry identifiers only, never bodies.
"""

import base64
import hashlib
import hmac
import json
import os
import threading
import time
from datetime import datetime, timedelta, timezone
from urllib.parse import quote

from flask import Flask, request
from google.api_core.exceptions import AlreadyExists, FailedPrecondition
from google.cloud import firestore, pubsub_v1, secretmanager
from werkzeug.exceptions import RequestEntityTooLarge

SECRETS = json.loads(os.environ["SIGNING_SECRETS"])  # provider -> projects/<p>/secrets/<id>
TOLERANCE = int(os.environ.get("SIGNATURE_TOLERANCE_SECONDS", "300"))
MAX_BODY = int(os.environ.get("MAX_BODY_BYTES", "262144"))
RETENTION = timedelta(days=int(os.environ.get("INBOX_RETENTION_DAYS", "7")))
TOPIC = os.environ["TOPIC"]
SECRET_CACHE_SECONDS = 300

DB = firestore.Client(database=os.environ["FIRESTORE_DATABASE"])
INBOX = DB.collection(os.environ.get("INBOX_COLLECTION", "events"))
PUBLISHER = pubsub_v1.PublisherClient()
SECRET_MANAGER = secretmanager.SecretManagerServiceClient()

_keys_cache: dict[str, tuple[float, list[bytes]]] = {}
_keys_lock = threading.Lock()

app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = MAX_BODY


def _log(severity: str, message: str, **fields: object) -> None:
    print(json.dumps({"severity": severity, "message": message, **fields}), flush=True)


def _json(status: int, **body: object):
    return (json.dumps(body), status, {"content-type": "application/json"})


def _key(secret: str) -> bytes:
    # Standard Webhooks secrets are "whsec_<base64>"; anything else is used as UTF-8 bytes.
    return base64.b64decode(secret[len("whsec_"):]) if secret.startswith("whsec_") else secret.encode()


def _keys(provider: str, max_age: float = SECRET_CACHE_SECONDS) -> list[bytes]:
    """Every secret in the latest version (space-separated: current first, then the ones being rotated out)."""
    now = time.monotonic()
    with _keys_lock:
        cached = _keys_cache.get(provider)
        if cached and now - cached[0] < max_age:
            return cached[1]
    version = SECRET_MANAGER.access_secret_version(name=f"{SECRETS[provider]}/versions/latest")
    keys = [_key(s) for s in version.payload.data.decode().split()]
    with _keys_lock:
        _keys_cache[provider] = (now, keys)
    return keys


def _valid(keys: list[bytes], msg_id: str, timestamp: str, body: bytes, header: str) -> bool:
    signed = f"{msg_id}.{timestamp}.".encode() + body
    expected = [base64.b64encode(hmac.new(k, signed, hashlib.sha256).digest()) for k in keys]
    for candidate in header.split():
        version, _, signature = candidate.partition(",")
        if version != "v1":
            continue
        if any(hmac.compare_digest(e, signature.encode()) for e in expected):
            return True
    return False


@app.errorhandler(RequestEntityTooLarge)
def _too_large(_error):
    return _json(413, error="body too large")


@app.post("/webhooks/<provider>")
def receive(provider: str):
    if provider not in SECRETS:
        return _json(404, error="unknown provider")

    msg_id = request.headers.get("webhook-id", "")
    timestamp = request.headers.get("webhook-timestamp", "")
    signature = request.headers.get("webhook-signature", "")
    if not msg_id or len(msg_id) > 256 or not timestamp.isdigit() or not signature:
        return _json(401, error="missing or malformed signature headers")
    if abs(time.time() - int(timestamp)) > TOLERANCE:
        return _json(401, error="timestamp outside the allowed window")

    body = request.get_data(cache=False)  # the raw bytes, never re-serialised JSON
    if len(body) > MAX_BODY:
        return _json(413, error="body too large")

    # A failure with cached keys may mean the secret was just rotated: read it again once.
    if not _valid(_keys(provider), msg_id, timestamp, body, signature) and not _valid(
        _keys(provider, max_age=30), msg_id, timestamp, body, signature
    ):
        _log("WARNING", "invalid signature", provider=provider, event_id=msg_id)
        return _json(401, error="invalid signature")

    ref = INBOX.document(f"{provider}:{quote(msg_id, safe='')}")
    now = datetime.now(timezone.utc)
    duplicate = False
    try:
        update_time = ref.create(
            {
                "provider": provider,
                "event_id": msg_id,
                "received_at": now,
                "body": body,
                "content_type": request.headers.get("content-type", ""),
                "status": "received",
                "expires_at": now + RETENTION,
            }
        ).update_time
    except AlreadyExists:
        snapshot = ref.get()
        if snapshot.get("status") != "received":
            _log("INFO", "duplicate", provider=provider, event_id=msg_id)
            return _json(200, status="duplicate")
        # Stored on an earlier delivery but never enqueued: this retry of the provider closes the gap.
        duplicate, update_time = True, snapshot.update_time

    message = json.dumps({"provider": provider, "event_id": msg_id}).encode()
    PUBLISHER.publish(TOPIC, message, provider=provider, event_id=msg_id).result(timeout=10)
    try:
        # Only if nothing changed since our write: never overwrite "processed" set by a fast processor.
        ref.update(
            {"status": "enqueued", "enqueued_at": datetime.now(timezone.utc)},
            option=DB.write_option(last_update_time=update_time),
        )
    except FailedPrecondition:
        pass

    _log("INFO", "re-enqueued" if duplicate else "accepted", provider=provider, event_id=msg_id)
    return _json(200, status="duplicate") if duplicate else _json(202, status="accepted")
