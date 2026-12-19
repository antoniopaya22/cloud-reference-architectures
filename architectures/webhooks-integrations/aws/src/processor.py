"""Idempotent processor fed by SQS (partial batch failures).

Each message is a reference {"provider", "event_id"} to an inbox item. An event already marked processed is
skipped, so a redelivered message or a replay from the DLQ produces a single effect. Failures go back to the
queue and, after maxReceiveCount deliveries, to the DLQ, which raises an alarm.
"""

import json
import logging
import os
from datetime import datetime, timezone

import boto3
from botocore.exceptions import ClientError

import outbound

LOG = logging.getLogger()
LOG.setLevel(logging.INFO)

DYNAMODB = boto3.client("dynamodb")
TABLE_NAME = os.environ["TABLE_NAME"]


def process(provider: str, event_id: str) -> None:
    pk = f"{provider}#{event_id}"
    item = DYNAMODB.get_item(TableName=TABLE_NAME, Key={"pk": {"S": pk}}, ConsistentRead=True).get("Item")
    if item is None:
        LOG.warning("event no longer in the inbox (expired?)", extra={"provider": provider, "event_id": event_id})
        return
    if item["status"]["S"] == "processed":
        LOG.info("event already processed", extra={"provider": provider, "event_id": event_id})
        return

    # The business effect. Here: forward the raw event to the third-party API.
    outbound.deliver(item["body"]["B"], item.get("content_type", {}).get("S", ""), provider, f"{provider}:{event_id}")

    try:
        DYNAMODB.update_item(
            TableName=TABLE_NAME,
            Key={"pk": {"S": pk}},
            UpdateExpression="SET #s = :processed, processed_at = :now",
            ConditionExpression="#s <> :processed",
            ExpressionAttributeNames={"#s": "status"},
            ExpressionAttributeValues={
                ":processed": {"S": "processed"},
                ":now": {"S": datetime.now(timezone.utc).isoformat()},
            },
        )
    except ClientError as err:
        if err.response["Error"]["Code"] != "ConditionalCheckFailedException":
            raise
    LOG.info("event processed", extra={"provider": provider, "event_id": event_id})


def handler(event: dict, _context: object) -> dict:
    failures = []
    for record in event["Records"]:
        try:
            ref = json.loads(record["body"])
            process(ref["provider"], ref["event_id"])
        except Exception:
            LOG.exception("message failed", extra={"message_id": record["messageId"]})
            failures.append({"itemIdentifier": record["messageId"]})
    return {"batchItemFailures": failures}
