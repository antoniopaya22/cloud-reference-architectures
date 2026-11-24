"""DLQ alarm: reads every consumer's DLQ topic in its own group and raises an alert per dead-lettered event.

The alert is an ERROR log line (ship logs to your alerting) and, if ALERT_WEBHOOK_URL is set, a JSON POST
(Slack/Teams/Alertmanager-compatible receivers). Reading the DLQ here does not consume it for the redrive:
each consumer group keeps its own offsets.
"""

import json
import logging
import os
import urllib.request

from confluent_kafka import Consumer

from common import TOPIC, beat, kafka_config

log = logging.getLogger("dlq-watch")
TOPICS = [f"{TOPIC}.{c}.dlq" for c in os.environ.get("CONSUMERS", "billing,notifications,analytics").split(",")]
WEBHOOK = os.environ.get("ALERT_WEBHOOK_URL", "")


def alert(text: str) -> None:
    log.error(text)
    if WEBHOOK.startswith("https://"):
        req = urllib.request.Request(
            WEBHOOK, data=json.dumps({"text": text}).encode(), headers={"content-type": "application/json"}
        )
        urllib.request.urlopen(req, timeout=10).close()  # noqa: S310 (https only, checked above)


def main() -> None:
    consumer = Consumer(kafka_config(**{"group.id": "dlqwatch", "auto.offset.reset": "earliest"}))
    consumer.subscribe(TOPICS)
    log.info("watching %s", ", ".join(TOPICS))
    while True:
        beat()
        msg = consumer.poll(5.0)
        if msg is None or msg.error():
            continue
        headers = {k: v.decode(errors="replace") for k, v in (msg.headers() or []) if v is not None}
        try:
            event_id = json.loads(msg.value()).get("id", "?")
        except (ValueError, AttributeError):
            event_id = headers.get("id", "?")
        alert(
            f"DLQ {msg.topic()}: event {event_id} (key {(msg.key() or b'').decode(errors='replace')})"
            f" failed in {headers.get('consumer', '?')}: {headers.get('error', '?')}"
        )


if __name__ == "__main__":
    main()
