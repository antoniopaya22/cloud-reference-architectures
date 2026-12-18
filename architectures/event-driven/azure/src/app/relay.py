"""Outbox relay: publishes unpublished outbox rows to the Service Bus topic, oldest first.

Lock a batch (FOR UPDATE SKIP LOCKED) -> send it -> mark it published -> commit. If the process dies after
sending and before committing, the rows are sent again on the next run: at-least-once delivery. The topic's
duplicate detection (MessageId = event ID) drops most of those resends; consumers deduplicate the rest.
"""

import json
import os
import time

from azure.identity import ManagedIdentityCredential
from azure.servicebus import ServiceBusClient, ServiceBusMessage

from db import connect

BATCH_SIZE = int(os.environ.get("RELAY_BATCH_SIZE", "50"))
POLL_SECONDS = int(os.environ.get("RELAY_POLL_SECONDS", "0"))
KEEP_PUBLISHED = "7 days"


def publish_batch(conn, sender) -> int:
    with conn.transaction():
        rows = conn.execute(
            "SELECT id, event_id, event_type, event_version, payload FROM outbox"
            " WHERE published_at IS NULL ORDER BY id LIMIT %s FOR UPDATE SKIP LOCKED",
            (BATCH_SIZE,),
        ).fetchall()
        if not rows:
            return 0
        batch = sender.create_message_batch()
        for _, event_id, event_type, version, payload in rows:
            batch.add_message(ServiceBusMessage(
                json.dumps(payload),
                message_id=str(event_id),  # broker-side duplicate detection
                subject=event_type,  # subscription filters route on it
                content_type="application/json",
                application_properties={"type": event_type, "version": version},
            ))
        sender.send_messages(batch)
        conn.execute("UPDATE outbox SET published_at = now() WHERE id = ANY(%s)", ([r[0] for r in rows],))
    return len(rows)


def main() -> None:
    deadline = time.monotonic() + POLL_SECONDS
    credential = ManagedIdentityCredential(client_id=os.environ["AZURE_CLIENT_ID"])
    published = 0
    with (
        ServiceBusClient(os.environ["SERVICEBUS_NAMESPACE"], credential) as client,
        client.get_topic_sender(os.environ["TOPIC_NAME"]) as sender,
        connect() as conn,
    ):
        while True:
            sent = publish_batch(conn, sender)
            published += sent
            if sent == BATCH_SIZE:
                continue  # more waiting: no pause
            if time.monotonic() >= deadline:
                break
            time.sleep(1)
        conn.execute(f"DELETE FROM outbox WHERE published_at < now() - interval '{KEEP_PUBLISHED}'")
    print(json.dumps({"published": published}))


if __name__ == "__main__":
    main()
