"""Billing consumer: records one charge per order.created event.

Idempotent by construction: the charge is a conditional write keyed by the event ID, so a redelivered or
republished event finds the row already there and is skipped. The write *is* the side effect.
"""

import os
from datetime import datetime, timezone

import boto3
from botocore.exceptions import ClientError

from consumer import LOG, handle_batch

CHARGES = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])


def process(envelope: dict) -> None:
    order = envelope["data"]
    try:
        CHARGES.put_item(
            Item={
                "event_id": envelope["id"],
                "order_id": order["order_id"],
                "customer_id": order["customer_id"],
                "amount_cents": order["amount_cents"],
                "currency": order["currency"],
                "charged_at": datetime.now(timezone.utc).isoformat(),
            },
            ConditionExpression="attribute_not_exists(event_id)",
        )
        LOG.info("charge recorded", extra={"event_id": envelope["id"], "order_id": order["order_id"]})
    except ClientError as err:
        if err.response["Error"]["Code"] != "ConditionalCheckFailedException":
            raise
        LOG.info("duplicate event skipped", extra={"event_id": envelope["id"]})


def handler(event: dict, _context: object) -> dict:
    return handle_batch(event, process)
