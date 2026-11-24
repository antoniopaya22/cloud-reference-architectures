"""Outbox relay (Cloud Run job): publishes unpublished outbox rows to Pub/Sub, then marks them.

Rows are locked with FOR UPDATE SKIP LOCKED, so two executions never publish the same row at once.
If the job dies after publishing and before COMMIT, the rows are published again on the next run:
delivery is at-least-once and consumers deduplicate on the envelope `id`.
"""

import json
import os
import time

from google.cloud import pubsub_v1
from google.cloud.sql.connector import Connector, IPTypes

TOPIC = os.environ["TOPIC"]
BATCH = int(os.environ.get("BATCH_SIZE", "100"))
POLL_SECONDS = int(os.environ.get("POLL_SECONDS", "0"))

# Ordering keys (the order id) keep the events of one order in sequence for every subscriber.
PUBLISHER = pubsub_v1.PublisherClient(
    publisher_options=pubsub_v1.types.PublisherOptions(enable_message_ordering=True)
)


def _log(severity: str, message: str, **fields: object) -> None:
    print(json.dumps({"severity": severity, "message": message, **fields}), flush=True)


def drain_once(conn) -> int:
    cur = conn.cursor()
    cur.execute(
        "SELECT id, event_type, event_version, aggregate_id, payload::text FROM outbox"
        " WHERE published_at IS NULL ORDER BY id LIMIT %s FOR UPDATE SKIP LOCKED",
        (BATCH,),
    )
    rows = cur.fetchall()
    if not rows:
        conn.rollback()
        return 0

    futures = [
        PUBLISHER.publish(TOPIC, payload.encode(), ordering_key=key, type=etype, version=str(version))
        for _, etype, version, key, payload in rows
    ]
    try:
        for future in futures:
            future.result(timeout=60)
    except Exception:
        conn.rollback()  # nothing is marked; everything is retried on the next run
        for key in {row[3] for row in rows}:
            PUBLISHER.resume_publish(TOPIC, key)
        raise

    cur.execute("UPDATE outbox SET published_at = now() WHERE id = ANY(%s)", ([row[0] for row in rows],))
    conn.commit()
    return len(rows)


def main() -> None:
    deadline = time.monotonic() + POLL_SECONDS
    with Connector(ip_type=IPTypes.PRIVATE, enable_iam_auth=True, refresh_strategy="lazy") as connector:
        conn = connector.connect(
            os.environ["DB_INSTANCE"], "pg8000", user=os.environ["DB_USER"], db=os.environ["DB_NAME"]
        )
        published = 0
        try:
            while True:
                count = drain_once(conn)
                published += count
                if count == BATCH:
                    continue  # more waiting: no pause
                if time.monotonic() >= deadline:
                    break
                time.sleep(1)
        finally:
            conn.close()
    _log("INFO", "relay run finished", published=published)


if __name__ == "__main__":
    main()
