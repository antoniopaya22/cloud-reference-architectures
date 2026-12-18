"""Notifications consumer: e-mails the customer once per order.created event.

Dedup key: the envelope "id". The consumer first records the ID (insert fails if it exists = duplicate,
skip), then sends. If sending fails, the marker is removed so the retry sends again.
"""

import json
import logging
import os

import azure.functions as func
from azure.communication.email import EmailClient
from azure.core.exceptions import ResourceExistsError
from azure.data.tables import TableClient
from azure.identity import ManagedIdentityCredential

app = func.FunctionApp()

credential = ManagedIdentityCredential(client_id=os.environ["AZURE_CLIENT_ID"])
sent = TableClient(endpoint=os.environ["TABLE_ENDPOINT"], table_name=os.environ["TABLE_NAME"], credential=credential)
email = EmailClient(os.environ["ACS_ENDPOINT"], credential) if os.environ.get("ACS_ENDPOINT") else None


def customer_address(customer_id: str) -> str | None:
    """Replace with a lookup in the service that owns customer data: events carry IDs, not addresses."""
    return None


def send(event: dict) -> None:
    data = event["data"]
    to = customer_address(data["customer_id"])
    if email is None or to is None:
        logging.info("would e-mail customer %s about order %s", data["customer_id"], data["order_id"])
        return
    email.begin_send({
        "senderAddress": os.environ["EMAIL_SENDER"],
        "recipients": {"to": [{"address": to}]},
        "content": {
            "subject": "We have your order",
            "plainText": f"Order {data['order_id']}: {data['amount_cents'] / 100:.2f} {data['currency']}.",
        },
    }).result()


@app.service_bus_topic_trigger(arg_name="msg", topic_name="%TOPIC_NAME%",
                               subscription_name="%SUBSCRIPTION_NAME%", connection="ServiceBusConnection")
def notifications(msg: func.ServiceBusMessage) -> None:
    event = json.loads(msg.get_body())
    if (event["type"], event["version"]) != ("order.created", 1):
        raise ValueError(f"unsupported event {event['type']} v{event['version']}")

    marker = {"PartitionKey": event["data"]["customer_id"], "RowKey": event["id"]}
    try:
        sent.create_entity(marker)
    except ResourceExistsError:
        logging.info("event %s already notified, skipped", event["id"])
        return
    try:
        send(event)
    except Exception:
        sent.delete_entity(partition_key=marker["PartitionKey"], row_key=marker["RowKey"])
        raise
