"""Shared loop of the SQS-fed consumers: one envelope per message, partial batch failures."""

import json
import logging
import os

LOG = logging.getLogger()
LOG.setLevel(logging.INFO)

SUPPORTED_VERSIONS = {int(v) for v in os.environ["SUPPORTED_VERSIONS"].split(",")}


def handle_batch(event: dict, process) -> dict:
    """Calls process(envelope) for each message. Only failed messages go back to the queue (and, after
    maxReceiveCount deliveries, to this consumer's DLQ); the rest of the batch is deleted."""
    failures = []
    for record in event["Records"]:
        try:
            envelope = json.loads(record["body"])["detail"]  # EventBridge event → our envelope
            if envelope.get("version") not in SUPPORTED_VERSIONS:
                raise ValueError(f"unsupported {envelope.get('type')} version {envelope.get('version')}")
            process(envelope)
        except Exception:
            LOG.exception("message failed", extra={"message_id": record["messageId"]})
            failures.append({"itemIdentifier": record["messageId"]})
    return {"batchItemFailures": failures}
