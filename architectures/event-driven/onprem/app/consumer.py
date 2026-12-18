"""Idempotent consumer. CONSUMER=billing|notifications|analytics picks the consumer group and the handler.

Per message: record the event id in <consumer>.processed_events and apply the side effect in the SAME
transaction, so a duplicate (relay resend, redelivery after a crash) is a no-op. Offsets are committed only
after the transaction commits. A message that still fails after MAX_ATTEMPTS goes to the consumer's own DLQ
topic and the partition moves on; the other consumer groups never notice.

    python consumer.py            # normal mode: group <consumer>, topic orders.events
    python consumer.py --redrive  # reprocess the DLQ once (group <consumer>-redrive), exit when caught up
"""

import json
import logging
import os
import smtplib
import sys
import time
from email.message import EmailMessage

import psycopg
from confluent_kafka import Consumer, Message, Producer

from common import TOPIC, beat, db, kafka_config

NAME = os.environ["CONSUMER"]
DLQ = f"{TOPIC}.{NAME}.dlq"
MAX_ATTEMPTS = int(os.environ.get("MAX_ATTEMPTS", "5"))
SUPPORTED = {"order.created": {1}}  # versions this consumer understands, per event type
log = logging.getLogger(NAME)


# --- side effects (run inside the dedup transaction; search_path is the consumer's own schema) ---------------


def billing(cur: psycopg.Cursor, event: dict) -> None:
    d = event["data"]
    cur.execute(
        "INSERT INTO charges (event_id, order_id, amount_cents, currency) VALUES (%s, %s, %s, %s)",
        (event["id"], d["order_id"], d["amount_cents"], d["currency"]),
    )


def notifications(_cur: psycopg.Cursor, event: dict) -> None:
    # Marked first, sent second: if the send fails the transaction rolls back and the mark goes with it.
    # If the commit fails after a send, the customer may get the email twice (rare, and harmless).
    d = event["data"]
    msg = EmailMessage()
    msg["From"] = os.environ.get("MAIL_FROM", "orders@example.com")
    msg["To"] = os.environ.get("NOTIFY_TO", "customer@example.com")  # a real service looks the customer up
    msg["Subject"] = f"Order {d['order_id']} received"
    msg.set_content(f"We received your order of {d['amount_cents'] / 100:.2f} {d['currency']}.")
    if host := os.environ.get("SMTP_HOST"):
        with smtplib.SMTP(host, int(os.environ.get("SMTP_PORT", "587")), timeout=10) as smtp:
            if os.environ.get("SMTP_STARTTLS", "true") == "true":
                smtp.starttls()
            smtp.send_message(msg)
    log.info("notified %s about order %s", msg["To"], d["order_id"])


def analytics(cur: psycopg.Cursor, event: dict) -> None:
    d = event["data"]
    cur.execute(
        "INSERT INTO order_events (event_id, event_type, event_version, occurred_at, order_id,"
        " customer_id, amount_cents, currency) VALUES (%s, %s, %s, %s, %s, %s, %s, %s)",
        (event["id"], event["type"], event["version"], event["occurred_at"], d["order_id"],
         d["customer_id"], d["amount_cents"], d["currency"]),
    )


HANDLERS = {"billing": billing, "notifications": notifications, "analytics": analytics}

# --- processing ------------------------------------------------------------------------------------------------

conn: psycopg.Connection | None = None


def process(event: dict) -> None:
    global conn
    if conn is None or conn.closed:
        conn = db()
    with conn.transaction(), conn.cursor() as cur:
        cur.execute("INSERT INTO processed_events (event_id) VALUES (%s) ON CONFLICT DO NOTHING", (event["id"],))
        if cur.rowcount == 0:
            log.info("duplicate %s ignored", event["id"])
            return
        HANDLERS[NAME](cur, event)


def handle(msg: Message) -> str | None:
    """Returns None when done (processed, duplicate or skipped) or the reason it must go to the DLQ."""
    try:
        event = json.loads(msg.value())
    except ValueError as exc:
        return f"not JSON: {exc}"
    versions = SUPPORTED.get(event.get("type"))
    if versions is None:
        return None  # a new event type on the topic is not this consumer's business
    if event.get("version") not in versions:
        return f"unsupported version {event.get('version')} of {event.get('type')}"
    for attempt in range(1, MAX_ATTEMPTS + 1):
        try:
            process(event)
            return None
        except Exception as exc:  # noqa: BLE001 (any failure is retried, then dead-lettered)
            error = f"{type(exc).__name__}: {exc}"
            log.warning("attempt %d/%d for %s failed: %s", attempt, MAX_ATTEMPTS, event.get("id"), error)
            if conn is not None and conn.broken:
                globals()["conn"] = None
            beat()
            time.sleep(min(2**attempt, 30))
    return error


def main(redrive: bool) -> int:
    group, source = (f"{NAME}-redrive", DLQ) if redrive else (NAME, TOPIC)
    consumer = Consumer(kafka_config(**{
        "group.id": group,
        "enable.auto.commit": False,  # commit only after the side effect is durable
        "auto.offset.reset": "earliest",
    }))
    dlq = Producer(kafka_config(**{"enable.idempotence": True, "acks": "all"}))
    consumer.subscribe([source])
    log.info("consuming %s as group %s", source, group)
    idle = 0
    while True:
        beat()
        msg = consumer.poll(1.0)
        if msg is None:
            idle += 1
            if redrive and idle >= 15:
                log.info("DLQ drained")
                return 0
            continue
        idle = 0
        if msg.error():
            log.warning("kafka: %s", msg.error())
            continue
        if error := handle(msg):
            if redrive:  # leave it in the DLQ (offset not committed) and stop for a human to look
                log.error("redrive of offset %d failed: %s", msg.offset(), error)
                return 1
            headers = (msg.headers() or []) + [("error", error.encode()), ("consumer", NAME.encode())]
            dlq.produce(DLQ, key=msg.key(), value=msg.value(), headers=headers)
            if dlq.flush(30):
                raise SystemExit("DLQ not acknowledged; exiting without committing so the message is retried")
            log.error("event at %s[%d]@%d sent to %s: %s", msg.topic(), msg.partition(), msg.offset(), DLQ, error)
        consumer.commit(message=msg, asynchronous=False)


if __name__ == "__main__":
    sys.exit(main(redrive="--redrive" in sys.argv))
