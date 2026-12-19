"""Idempotent processor: claims inbox rows with SKIP LOCKED, calls the third-party API, marks them processed.

A claim moves one row to `processing`, counts the attempt and leases it for LEASE_SECONDS, in one statement;
a worker that dies mid-event leaves a lease that simply expires. Outcomes:
  success            → `processed` (never claimed again: a redelivery cannot produce a second effect)
  transient failure  → back to `received` with a growing, jittered delay; after MAX_DELIVERY_ATTEMPTS → `dead`
  permanent failure  → `dead` at once (the third party answered 4xx: retrying would not help)
`dead` rows are the dead-letter set: an alert fires on them and replay_dead() puts them back in the queue.

Outbound calls: timeout, a few retries with exponential back-off and full jitter (Retry-After honoured), an
Idempotency-Key header, and a circuit breaker that stops claiming while the third party is down.
"""

import os
import pathlib
import random
import signal
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import psycopg
from psycopg.rows import dict_row

from common import connect, env_float, env_int, log

TARGET_URL = os.environ.get("TARGET_URL", "")
TARGET_TIMEOUT = env_float("TARGET_TIMEOUT_SECONDS", 5)
TARGET_MAX_ATTEMPTS = env_int("TARGET_MAX_ATTEMPTS", 3)
BACKOFF_BASE, BACKOFF_CAP = 0.5, 8.0
RETRYABLE = {408, 429, 500, 502, 503, 504}

MAX_DELIVERY_ATTEMPTS = env_int("MAX_DELIVERY_ATTEMPTS", 5)
RETRY_BASE = env_float("RETRY_BASE_SECONDS", 10)
RETRY_MAX = env_float("RETRY_MAX_SECONDS", 600)
LEASE_SECONDS = env_int("LEASE_SECONDS", 300)
POLL_SECONDS = env_float("POLL_SECONDS", 1)
PURGE_EVERY = env_int("PURGE_INTERVAL_SECONDS", 3600)
METRICS_PORT = env_int("METRICS_PORT", 9100)
HEARTBEAT = pathlib.Path("/tmp/heartbeat")

CLAIM = """
UPDATE inbox
SET status = 'processing', attempts = attempts + 1, available_at = now() + make_interval(secs => %s)
WHERE id = (
  SELECT id FROM inbox
  WHERE status IN ('received', 'processing') AND available_at <= now()
  ORDER BY available_at
  LIMIT 1
  FOR UPDATE SKIP LOCKED
)
RETURNING id, provider, event_id, content_type, body, attempts
"""

STOP = threading.Event()


class PermanentError(Exception):
    """The third party rejected the request for good (4xx other than 408/429)."""


class Breaker:
    """In-memory circuit breaker for TARGET_URL (one per worker process).

    FAILURE_THRESHOLD consecutive failed events open it for COOLDOWN seconds: the worker stops claiming, so
    events wait in the inbox without spending attempts. After the cool-down the next event is the trial call
    (half-open): success closes it, failure opens it again.
    """

    def __init__(self, threshold: int, cooldown: float) -> None:
        self.threshold, self.cooldown = threshold, cooldown
        self.failures = 0
        self.open_until = 0.0

    def remaining(self) -> float:
        return max(0.0, self.open_until - time.monotonic())

    def success(self) -> None:
        if self.failures >= self.threshold:
            log("circuit closed", target=TARGET_URL)
        self.failures, self.open_until = 0, 0.0

    def failure(self) -> None:
        self.failures += 1
        if self.failures >= self.threshold:
            self.open_until = time.monotonic() + self.cooldown
            log("circuit open", target=TARGET_URL, consecutive_failures=self.failures, cooldown_s=self.cooldown)


BREAKER = Breaker(env_int("BREAKER_FAILURE_THRESHOLD", 5), env_float("BREAKER_COOLDOWN_SECONDS", 60))


def _retry_after(value: str | None) -> float | None:
    try:
        return float(value) if value else None
    except ValueError:
        return None  # an HTTP date: ignore it and use our own back-off


def deliver(event: dict) -> None:
    """The business effect: forward the raw event to the third party. Raises on failure."""
    key = f"{event['provider']}:{event['event_id']}"
    if not TARGET_URL:
        log("effect applied (no TARGET_URL, sample only)", idempotency_key=key)
        return
    request = urllib.request.Request(
        TARGET_URL, data=bytes(event["body"]), method="POST",
        headers={
            "content-type": event["content_type"] or "application/octet-stream",
            "idempotency-key": key,  # lets the third party deduplicate our own retries
            "webhook-provider": event["provider"],
        },
    )
    for attempt in range(1, TARGET_MAX_ATTEMPTS + 1):
        retry_after = None
        try:
            with urllib.request.urlopen(request, timeout=TARGET_TIMEOUT) as response:
                response.read()
                return
        except urllib.error.HTTPError as err:
            if err.code not in RETRYABLE:
                raise PermanentError(f"target answered {err.code}") from err
            retry_after = _retry_after(err.headers.get("retry-after"))
            error = f"target answered {err.code}"
        except (urllib.error.URLError, TimeoutError, ConnectionError, OSError) as err:
            error = f"target unreachable: {err}"
        if attempt == TARGET_MAX_ATTEMPTS:
            raise RuntimeError(error)
        delay = random.uniform(0, min(BACKOFF_CAP, BACKOFF_BASE * 2 ** (attempt - 1)))  # full jitter
        if retry_after is not None:
            delay = min(BACKOFF_CAP, max(delay, retry_after))
        log("target call failed, retrying", idempotency_key=key, attempt=attempt, error=error, delay_s=round(delay, 2))
        time.sleep(delay)


def queue_delay(attempts: int) -> float:
    """Delay before the next attempt of an event: exponential with equal jitter, capped."""
    delay = min(RETRY_MAX, RETRY_BASE * 2 ** (attempts - 1))
    return delay / 2 + random.uniform(0, delay / 2)


def process(conn: psycopg.Connection, event: dict) -> None:
    ids = {"provider": event["provider"], "event_id": event["event_id"], "attempt": event["attempts"]}
    try:
        deliver(event)
    except PermanentError as err:
        BREAKER.success()  # the third party is up; this event is what it refuses
        conn.execute("UPDATE inbox SET status = 'dead', last_error = %s WHERE id = %s", (str(err), event["id"]))
        log("event dead-lettered (permanent failure)", error=str(err), **ids)
        return
    except Exception as err:  # noqa: BLE001
        BREAKER.failure()
        if event["attempts"] >= MAX_DELIVERY_ATTEMPTS:
            conn.execute("UPDATE inbox SET status = 'dead', last_error = %s WHERE id = %s", (str(err)[:500], event["id"]))
            log("event dead-lettered (attempts exhausted)", error=str(err), **ids)
        else:
            delay = queue_delay(event["attempts"])
            conn.execute(
                "UPDATE inbox SET status = 'received', last_error = %s, available_at = now() + make_interval(secs => %s)"
                " WHERE id = %s",
                (str(err)[:500], delay, event["id"]),
            )
            log("event failed, will retry", error=str(err), delay_s=round(delay, 1), **ids)
        return
    BREAKER.success()
    conn.execute(
        "UPDATE inbox SET status = 'processed', processed_at = now(), last_error = NULL"
        " WHERE id = %s AND status = 'processing'",
        (event["id"],),
    )
    log("event processed", **ids)


# --- metrics for Prometheus (backend network only) ------------------------------------------------

METRICS_SQL = """
SELECT status, count(*), coalesce(extract(epoch FROM now() - min(received_at)), 0)
FROM inbox WHERE status IN ('received', 'processing', 'dead') GROUP BY status
"""


class Metrics(BaseHTTPRequestHandler):
    def log_message(self, fmt: str, *args: object) -> None:
        pass

    def do_GET(self) -> None:  # noqa: N802
        if self.path != "/metrics":
            self.send_error(404)
            return
        try:
            with connect() as conn:
                rows = {r[0]: r for r in conn.execute(METRICS_SQL).fetchall()}
        except psycopg.Error:
            self.send_error(503)
            return
        lines = [
            "# HELP webhooks_inbox_events Inbox rows by status (processed rows are not counted).",
            "# TYPE webhooks_inbox_events gauge",
        ]
        for status in ("received", "processing", "dead"):
            lines.append(f'webhooks_inbox_events{{status="{status}"}} {rows[status][1] if status in rows else 0}')
        lines += [
            "# HELP webhooks_inbox_oldest_seconds Age of the oldest row by status.",
            "# TYPE webhooks_inbox_oldest_seconds gauge",
        ]
        for status in ("received", "processing", "dead"):
            lines.append(f'webhooks_inbox_oldest_seconds{{status="{status}"}} {float(rows[status][2]) if status in rows else 0}')
        lines += [
            "# HELP webhooks_breaker_open 1 while this worker's circuit breaker is open.",
            "# TYPE webhooks_breaker_open gauge",
            f"webhooks_breaker_open {1 if BREAKER.remaining() > 0 else 0}",
        ]
        data = ("\n".join(lines) + "\n").encode()
        self.send_response(200)
        self.send_header("content-type", "text/plain; version=0.0.4")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


# --- main loop ----------------------------------------------------------------------------------------

def main() -> None:
    signal.signal(signal.SIGTERM, lambda *_: STOP.set())  # finish the event in hand, then exit
    server = ThreadingHTTPServer(("0.0.0.0", METRICS_PORT), Metrics)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    log("worker started", target=TARGET_URL or None, max_delivery_attempts=MAX_DELIVERY_ATTEMPTS)
    last_purge = 0.0
    while not STOP.is_set():
        HEARTBEAT.touch()
        wait = BREAKER.remaining()
        if wait > 0:  # third party down: leave events in the inbox instead of burning their attempts
            STOP.wait(min(wait, 5))
            continue
        try:
            with connect() as conn:
                conn.row_factory = dict_row
                while not STOP.is_set():
                    HEARTBEAT.touch()
                    if time.monotonic() - last_purge > PURGE_EVERY:
                        purged = conn.execute("SELECT purge_inbox() AS n").fetchone()["n"]
                        log("inbox purged", rows=purged)
                        last_purge = time.monotonic()
                    if BREAKER.remaining() > 0:
                        break
                    event = conn.execute(CLAIM, (LEASE_SECONDS,)).fetchone()
                    if event is None:
                        STOP.wait(POLL_SECONDS)
                        continue
                    process(conn, event)
        except psycopg.OperationalError as err:
            log("database unavailable", error=str(err))
            STOP.wait(5)
    log("worker stopped")


if __name__ == "__main__":
    main()
