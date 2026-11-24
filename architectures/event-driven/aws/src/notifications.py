"""Notifications consumer: sends one e-mail per order.created event.

Mark, then send: a conditional write keyed by the event ID claims the event; a duplicate finds the marker
and is skipped. If sending fails the marker is removed so the retry can send. (A crash between the two
loses that one e-mail; send first and mark after if a duplicate e-mail is the lesser evil.)
"""

import os
import time

import boto3
from botocore.exceptions import ClientError

from consumer import LOG, handle_batch

MARKERS = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])
SES = boto3.client("sesv2")
SENDER = os.environ.get("SENDER", "-")  # "-": log instead of sending
MARKER_TTL = 14 * 24 * 3600  # longer than any redelivery: DLQ retention is 14 days


def process(envelope: dict) -> None:
    try:
        MARKERS.put_item(
            Item={"event_id": envelope["id"], "expires_at": int(time.time()) + MARKER_TTL},
            ConditionExpression="attribute_not_exists(event_id)",
        )
    except ClientError as err:
        if err.response["Error"]["Code"] != "ConditionalCheckFailedException":
            raise
        LOG.info("duplicate event skipped", extra={"event_id": envelope["id"]})
        return

    order = envelope["data"]
    try:
        if SENDER == "-":
            LOG.info("would send order confirmation", extra={"order_id": order["order_id"]})
            return
        # The event carries the customer ID, not personal data: a real consumer looks the address up.
        # This sample sends to the verified sender itself, which also works in the SES sandbox.
        SES.send_email(
            FromEmailAddress=SENDER,
            Destination={"ToAddresses": [SENDER]},
            Content={"Simple": {
                "Subject": {"Data": f"Order {order['order_id']} received"},
                "Body": {"Text": {"Data": f"Amount: {order['amount_cents'] / 100:.2f} {order['currency']}"}},
            }},
        )
    except Exception:
        MARKERS.delete_item(Key={"event_id": envelope["id"]})
        raise


def handler(event: dict, _context: object) -> dict:
    return handle_batch(event, process)
