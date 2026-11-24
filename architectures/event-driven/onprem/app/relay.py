"""Outbox relay: publishes unpublished outbox rows to Kafka, then marks them, in one database transaction.

Rows are locked with FOR UPDATE SKIP LOCKED, so a second relay never blocks or double-publishes a batch the
first one holds. A crash after the produce and before the commit publishes the batch again on restart:
delivery is at least once and consumers deduplicate on the event id.
"""

import json
import logging
import os
import time

import psycopg
from confluent_kafka import Producer

from common import TOPIC, beat, db, kafka_config

log = logging.getLogger("relay")
BATCH = int(os.environ.get("RELAY_BATCH", "100"))
IDLE_SECONDS = float(os.environ.get("RELAY_POLL_SECONDS", "1"))

producer = Producer(
    kafka_config(**{
        "enable.idempotence": True,  # no duplicates or reordering from producer retries
        "acks": "all",
        "linger.ms": 5,
        "compression.type": "lz4",
    })
)


def publish_batch(conn: psycopg.Connection) -> int:
    failures: list = []
    with conn.transaction():
        rows = conn.execute(
            "SELECT id, event_id, event_type, event_version, aggregate_id, payload FROM outbox"
            " WHERE published_at IS NULL ORDER BY id LIMIT %s FOR UPDATE SKIP LOCKED",
            (BATCH,),
        ).fetchall()
        if not rows:
            return 0
        for _, event_id, event_type, version, key, payload in rows:
            producer.produce(
                TOPIC,
                key=key,  # order id: same partition, same order, for every event of one order
                value=json.dumps(payload).encode(),
                headers={"id": str(event_id), "type": event_type, "version": str(version)},
                on_delivery=lambda err, _msg: err and failures.append(err),
            )
        if producer.flush(30) or failures:  # raising rolls back: the rows stay unpublished
            raise RuntimeError(f"Kafka did not acknowledge the batch: {failures[:1]}")
        conn.execute("UPDATE outbox SET published_at = now() WHERE id = ANY(%s)", ([r[0] for r in rows],))
    log.info("published %d events", len(rows))
    return len(rows)


def main() -> None:
    conn = None
    while True:
        beat()
        try:
            if conn is None or conn.closed:
                conn = db()
            if publish_batch(conn) < BATCH:
                time.sleep(IDLE_SECONDS)
        except (psycopg.Error, RuntimeError) as exc:
            log.warning("relay cycle failed, retrying: %s", exc)
            if conn is not None and conn.broken:
                conn = None
            time.sleep(5)


if __name__ == "__main__":
    main()
