"""Outbound call to the third-party API: a timeout on every attempt, retries with exponential back-off and full
jitter, and a circuit breaker that stops calling while the third party keeps failing.

Only the standard library, so there is nothing to vendor. The breaker lives in the function instance's memory:
each warm instance learns on its own that the third party is down, which is enough to stop hammering it.
"""

import logging
import os
import random
import time
import urllib.error
import urllib.request
from email.utils import parsedate_to_datetime

LOG = logging.getLogger()

TARGET_URL = os.environ.get("TARGET_URL", "")
TIMEOUT_SECONDS = float(os.environ.get("TARGET_TIMEOUT_SECONDS", "5"))
MAX_ATTEMPTS = int(os.environ.get("TARGET_MAX_ATTEMPTS", "3"))
BASE_DELAY_SECONDS = 0.5
MAX_DELAY_SECONDS = 8.0


class PermanentError(Exception):
    """The third party rejected the request (4xx other than 408/429): retrying will not help."""


class CircuitOpenError(Exception):
    """The third party failed repeatedly; calls are suspended until the cool-down ends."""


class CircuitBreaker:
    def __init__(self, threshold: int, cooldown_seconds: float) -> None:
        self.threshold = threshold
        self.cooldown_seconds = cooldown_seconds
        self.failures = 0
        self.opened_at: float | None = None

    def allow(self) -> bool:
        # Closed, or open long enough to let one trial call through (half-open).
        return self.opened_at is None or time.monotonic() - self.opened_at >= self.cooldown_seconds

    def record_success(self) -> None:
        self.failures = 0
        self.opened_at = None

    def record_failure(self) -> None:
        self.failures += 1
        if self.failures >= self.threshold:
            self.opened_at = time.monotonic()


BREAKER = CircuitBreaker(
    threshold=int(os.environ.get("BREAKER_FAILURE_THRESHOLD", "5")),
    cooldown_seconds=float(os.environ.get("BREAKER_COOLDOWN_SECONDS", "60")),
)


def _retry_after(value: str | None) -> float | None:
    if not value:
        return None
    try:
        return max(0.0, float(value))
    except ValueError:
        try:
            return max(0.0, parsedate_to_datetime(value).timestamp() - time.time())
        except (TypeError, ValueError):
            return None


def deliver(body: bytes, content_type: str, provider: str, idempotency_key: str) -> None:
    """POSTs the event to TARGET_URL. Raises when it could not be delivered, so the message is retried later."""
    if not TARGET_URL:
        LOG.info("no TARGET_URL configured, event only logged", extra={"idempotency_key": idempotency_key})
        return
    if not BREAKER.allow():
        raise CircuitOpenError("third party failing, calls suspended")

    error = ""
    for attempt in range(1, MAX_ATTEMPTS + 1):
        retry_after = None
        request = urllib.request.Request(
            TARGET_URL,
            data=body,
            method="POST",
            headers={
                "content-type": content_type or "application/octet-stream",
                "idempotency-key": idempotency_key,  # lets the third party drop our own redeliveries
                "webhook-provider": provider,
            },
        )
        try:
            with urllib.request.urlopen(request, timeout=TIMEOUT_SECONDS) as response:
                response.read()
            BREAKER.record_success()
            return
        except urllib.error.HTTPError as err:
            if err.code < 500 and err.code not in (408, 429):
                BREAKER.record_success()  # it answered: the third party is up, the request is wrong
                raise PermanentError(f"target answered {err.code}") from err
            retry_after = _retry_after(err.headers.get("Retry-After"))
            error = f"HTTP {err.code}"
        except (urllib.error.URLError, TimeoutError, OSError) as err:
            error = type(err).__name__

        if attempt < MAX_ATTEMPTS:
            backoff = random.uniform(0, min(MAX_DELAY_SECONDS, BASE_DELAY_SECONDS * 2 ** (attempt - 1)))
            delay = min(MAX_DELAY_SECONDS, retry_after if retry_after is not None else backoff)
            LOG.warning("target call failed, retrying", extra={"attempt": attempt, "error": error, "delay": delay})
            time.sleep(delay)

    BREAKER.record_failure()
    raise RuntimeError(f"target unavailable after {MAX_ATTEMPTS} attempts: {error}")
