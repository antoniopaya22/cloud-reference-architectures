"""Idempotent webhook processor on Azure Functions, triggered by the Service Bus queue.

Each message is {"provider", "event_id"}: a reference to the inbox item. The processor skips events already
marked processed, applies the effect (POST the raw body to TARGET_URL, with a timeout, retries with exponential
back-off and full jitter, and a circuit breaker) and then marks the item processed. Raising abandons the
message; after max_delivery_count deliveries Service Bus moves it to the dead-letter subqueue.
"""

import base64
import json
import logging
import os
import random
import threading
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from urllib.parse import quote

import azure.functions as func
from azure.core import MatchConditions
from azure.cosmos import CosmosClient, exceptions
from azure.identity import ManagedIdentityCredential

app = func.FunctionApp()

TARGET_URL = os.environ.get("TARGET_URL", "")
TIMEOUT = float(os.environ.get("TARGET_TIMEOUT_SECONDS", "5"))
MAX_ATTEMPTS = int(os.environ.get("TARGET_MAX_ATTEMPTS", "3"))
BREAKER_THRESHOLD = int(os.environ.get("BREAKER_FAILURE_THRESHOLD", "5"))
BREAKER_COOLDOWN = float(os.environ.get("BREAKER_COOLDOWN_SECONDS", "60"))
BACKOFF_BASE, BACKOFF_CAP = 0.5, 8.0
RETRYABLE = {408, 429, 500, 502, 503, 504}

INBOX = (
    CosmosClient(os.environ["COSMOS_ENDPOINT"], credential=ManagedIdentityCredential(client_id=os.environ["AZURE_CLIENT_ID"]))
    .get_database_client(os.environ["COSMOS_DATABASE"])
    .get_container_client(os.environ["COSMOS_CONTAINER"])
)


class PermanentError(Exception):
    """The third party refused the event (4xx): retrying will not help, it ends in the dead-letter subqueue."""


class CircuitBreaker:
    """Per-instance breaker: after `threshold` consecutive failed events it opens for `cooldown` seconds and
    calls fail fast; then one trial call (half-open) decides whether it closes again."""

    def __init__(self, threshold: int, cooldown: float) -> None:
        self.threshold, self.cooldown = threshold, cooldown
        self.failures, self.opened_at = 0, 0.0
        self.lock = threading.Lock()

    def allow(self) -> bool:
        with self.lock:
            if self.failures < self.threshold:
                return True
            if time.monotonic() - self.opened_at >= self.cooldown:
                self.opened_at = time.monotonic()  # half-open: let this call through, hold the others
                return True
            return False

    def record(self, ok: bool) -> None:
        with self.lock:
            if ok:
                self.failures = 0
            else:
                self.failures += 1
                if self.failures >= self.threshold:
                    self.opened_at = time.monotonic()


breaker = CircuitBreaker(BREAKER_THRESHOLD, BREAKER_COOLDOWN)


def _delay(attempt: int, retry_after: str | None) -> float:
    if retry_after and retry_after.isdigit():
        return min(float(retry_after), BACKOFF_CAP)
    return random.uniform(0, min(BACKOFF_CAP, BACKOFF_BASE * 2 ** attempt))  # full jitter


def forward(item: dict) -> None:
    """POST the raw body to the third party. Raises when the event could not be delivered."""
    if not TARGET_URL:
        logging.info("no TARGET_URL: provider=%s event_id=%s handled (sample effect)", item["provider"], item["event_id"])
        return
    if not breaker.allow():
        raise RuntimeError("circuit open: third party failing, message goes back to the queue")

    request = urllib.request.Request(
        TARGET_URL,
        data=base64.b64decode(item["body_b64"]),
        method="POST",
        headers={
            "content-type": item.get("content_type") or "application/json",
            "idempotency-key": f"{item['provider']}:{item['event_id']}",  # lets the third party deduplicate too
            "webhook-provider": item["provider"],
        },
    )
    for attempt in range(MAX_ATTEMPTS):
        retry_after = None
        try:
            with urllib.request.urlopen(request, timeout=TIMEOUT) as response:  # noqa: S310 (https only, set by Terraform)
                logging.info("delivered event_id=%s status=%s attempt=%d", item["event_id"], response.status, attempt + 1)
                breaker.record(True)
                return
        except urllib.error.HTTPError as err:
            if err.code not in RETRYABLE:
                breaker.record(True)  # the third party is up; it rejected this event
                raise PermanentError(f"third party answered {err.code}") from err
            retry_after = err.headers.get("retry-after")
            logging.warning("event_id=%s attempt=%d got %s", item["event_id"], attempt + 1, err.code)
        except (urllib.error.URLError, TimeoutError) as err:
            logging.warning("event_id=%s attempt=%d failed: %s", item["event_id"], attempt + 1, err)
        if attempt + 1 < MAX_ATTEMPTS:
            time.sleep(_delay(attempt, retry_after))
    breaker.record(False)
    raise RuntimeError(f"third party unavailable after {MAX_ATTEMPTS} attempts")


def _mark_processed(item: dict) -> None:
    item["status"] = "processed"
    item["processed_at"] = datetime.now(timezone.utc).isoformat()
    INBOX.replace_item(item["id"], item, etag=item["_etag"], match_condition=MatchConditions.IfNotModified)


@app.service_bus_queue_trigger(arg_name="msg", queue_name="%QUEUE_NAME%", connection="ServiceBusConnection")
def process(msg: func.ServiceBusMessage) -> None:
    ref = json.loads(msg.get_body())
    provider, event_id = ref["provider"], ref["event_id"]
    item_id = quote(event_id, safe="")
    try:
        item = INBOX.read_item(item_id, partition_key=provider)
    except exceptions.CosmosResourceNotFoundError:
        logging.warning("event_id=%s not in the inbox (expired?), dropped", event_id)
        return
    if item.get("status") == "processed":
        logging.info("event_id=%s already processed, skipped", event_id)
        return

    forward(item)

    try:
        _mark_processed(item)
    except exceptions.CosmosAccessConditionFailedError:
        # Changed since we read it: the receiver marked it enqueued, or another delivery finished first.
        item = INBOX.read_item(item_id, partition_key=provider)
        if item.get("status") != "processed":
            _mark_processed(item)
    logging.info("processed provider=%s event_id=%s delivery=%s", provider, event_id, msg.delivery_count)
