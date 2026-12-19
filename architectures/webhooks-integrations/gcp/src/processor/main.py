"""Webhook processor: Pub/Sub push of {"provider", "event_id"}, idempotent on that pair.

It reads the raw event from the inbox, skips it if it was already processed, forwards it to the third-party API
(TARGET_URL) with a timeout, retries with exponential back-off and full jitter, and a circuit breaker, then marks
it processed. Any non-2xx answer makes Pub/Sub redeliver; after max_delivery_attempts the message goes to the
dead-letter topic. Logs carry identifiers only, never bodies.
"""

import base64
import json
import os
import random
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from urllib.parse import quote

import functions_framework
from google.cloud import firestore

DB = firestore.Client(database=os.environ["FIRESTORE_DATABASE"])
INBOX = DB.collection(os.environ.get("INBOX_COLLECTION", "events"))

TARGET_URL = os.environ.get("TARGET_URL", "")
TIMEOUT = float(os.environ.get("TARGET_TIMEOUT_SECONDS", "5"))
ATTEMPTS = int(os.environ.get("TARGET_MAX_ATTEMPTS", "3"))
BACKOFF_BASE, BACKOFF_CAP = 0.5, 8.0
BREAKER_THRESHOLD = int(os.environ.get("BREAKER_FAILURE_THRESHOLD", "5"))
BREAKER_COOLDOWN = float(os.environ.get("BREAKER_COOLDOWN_SECONDS", "60"))

# Circuit breaker of this instance (one event at a time per instance, so no lock is needed).
_failures = 0
_open_until = 0.0


class PermanentError(Exception):
    """The third party rejected the request (4xx other than 408/429): retrying now will not help."""


def _log(severity: str, message: str, **fields: object) -> None:
    print(json.dumps({"severity": severity, "message": message, **fields}), flush=True)


def _delay(attempt: int, retry_after: str | None) -> float:
    if retry_after and retry_after.isdigit():
        return min(BACKOFF_CAP, float(retry_after))
    return random.uniform(0, min(BACKOFF_CAP, BACKOFF_BASE * 2 ** (attempt - 1)))  # full jitter


def _call_target(body: bytes, content_type: str, provider: str, key: str) -> int:
    headers = {
        "content-type": content_type or "application/json",
        "idempotency-key": key,  # lets the third party deduplicate our own retries
        "webhook-provider": provider,
    }
    for attempt in range(1, ATTEMPTS + 1):
        retry_after = None
        try:
            req = urllib.request.Request(TARGET_URL, data=body, headers=headers, method="POST")
            with urllib.request.urlopen(req, timeout=TIMEOUT) as response:
                return response.status
        except urllib.error.HTTPError as error:
            if error.code < 500 and error.code not in (408, 429):
                raise PermanentError(f"target answered {error.code}") from error
            last, retry_after = error, error.headers.get("retry-after")
        except (urllib.error.URLError, TimeoutError, OSError) as error:
            last = error
        if attempt == ATTEMPTS:
            raise last
        time.sleep(_delay(attempt, retry_after))
    raise RuntimeError("unreachable")


@firestore.transactional
def _mark_processed(transaction, ref) -> None:
    snapshot = ref.get(transaction=transaction)
    if snapshot.exists and snapshot.get("status") != "processed":
        transaction.update(ref, {"status": "processed", "processed_at": datetime.now(timezone.utc)})


@functions_framework.http
def handle(request):
    global _failures, _open_until

    envelope = request.get_json(silent=True) or {}
    message = envelope.get("message") or {}
    try:
        reference = json.loads(base64.b64decode(message["data"]))
        provider, event_id = reference["provider"], reference["event_id"]
    except (KeyError, TypeError, ValueError):
        _log("ERROR", "unreadable message", message_id=message.get("messageId"))
        return ("unreadable message", 400)  # retried, then dead-lettered for a human to look at

    fields = {"provider": provider, "event_id": event_id, "attempt": envelope.get("deliveryAttempt")}
    ref = INBOX.document(f"{provider}:{quote(event_id, safe='')}")
    snapshot = ref.get()
    if not snapshot.exists:
        _log("WARNING", "not in the inbox (expired?), skipped", **fields)
        return ("", 204)
    if snapshot.get("status") == "processed":
        _log("INFO", "duplicate, already processed", **fields)
        return ("", 204)

    if TARGET_URL:
        if time.monotonic() < _open_until:
            _log("WARNING", "circuit open, not calling the target", **fields)
            return ("circuit open", 503)  # Pub/Sub retries later with its back-off
        try:
            status = _call_target(snapshot.get("body"), snapshot.get("content_type"), provider, f"{provider}:{event_id}")
        except PermanentError as error:
            _log("ERROR", "target rejected the event", error=str(error), **fields)
            return ("target rejected the event", 500)
        except Exception as error:  # noqa: BLE001 - any transport failure counts against the breaker
            _failures += 1
            if _failures >= BREAKER_THRESHOLD:
                _open_until = time.monotonic() + BREAKER_COOLDOWN
                _log("WARNING", "circuit opened", failures=_failures, cooldown_s=BREAKER_COOLDOWN)
            _log("ERROR", "target unavailable", error=type(error).__name__, **fields)
            return ("target unavailable", 503)
        _failures, _open_until = 0, 0.0
        _log("INFO", "forwarded", target_status=status, **fields)
    else:
        _log("INFO", "processed (no TARGET_URL, sample effect)", **fields)

    _mark_processed(DB.transaction(), ref)
    return ("", 204)
