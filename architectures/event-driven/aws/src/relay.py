"""Outbox relay: publishes unsent outbox rows to EventBridge, then marks them as published.

Rows are locked with FOR UPDATE SKIP LOCKED, so two relays never publish the same row at the same time.
If the function dies after PutEvents and before COMMIT, the rows are published again on the next run:
delivery is at-least-once and consumers deduplicate on the envelope "id".
"""

import logging
import os
import time

import boto3

from data_api import param, transaction

LOG = logging.getLogger()
LOG.setLevel(logging.INFO)

EVENTS = boto3.client("events")
BUS = os.environ["EVENT_BUS_NAME"]
SOURCE = os.environ["EVENT_SOURCE"]
POLL_SECONDS = int(os.environ.get("POLL_SECONDS", "0"))
BATCH = 10  # PutEvents accepts up to 10 entries


def handler(_event: dict, context) -> dict:
    deadline = time.monotonic() + POLL_SECONDS
    _purge_old_rows()
    published = 0
    while context.get_remaining_time_in_millis() > 15_000:
        sent = _publish_batch()
        published += sent
        if sent == 0:
            if time.monotonic() >= deadline:
                break
            time.sleep(1)
    LOG.info("relay run finished", extra={"published": published})
    return {"published": published}


def _publish_batch() -> int:
    with transaction() as execute:
        rows = execute(
            "SELECT id, event_type, payload::text AS payload FROM outbox "
            "WHERE published_at IS NULL ORDER BY id LIMIT :n FOR UPDATE SKIP LOCKED",
            [param("n", BATCH)],
        )
        if not rows:
            return 0

        result = EVENTS.put_events(Entries=[
            {"EventBusName": BUS, "Source": SOURCE, "DetailType": r["event_type"], "Detail": r["payload"]}
            for r in rows
        ])
        sent = [r["id"] for r, entry in zip(rows, result["Entries"]) if "EventId" in entry]
        if sent:
            ids = ", ".join(str(int(i)) for i in sent)  # integers from our own query: safe to inline
            execute(f"UPDATE outbox SET published_at = now() WHERE id IN ({ids})")

    if result["FailedEntryCount"]:
        # The failed rows stay unpublished and go out on the next run; failing the run makes the alarm fire.
        raise RuntimeError(f"{result['FailedEntryCount']} of {len(rows)} events were not accepted by EventBridge")
    return len(sent)


def _purge_old_rows() -> None:
    # Published rows are only needed for a while (debugging, manual replays); keep the table small.
    with transaction() as execute:
        execute(
            "DELETE FROM outbox WHERE id IN (SELECT id FROM outbox "
            "WHERE published_at < now() - interval '7 days' LIMIT 1000)"
        )
