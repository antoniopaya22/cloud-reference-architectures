"""Billing consumer: records one charge per order.created event.

Dedup key: the envelope "id" (the outbox event ID), used as the row key. A redelivered event finds its row
already there and is skipped, so the insert is both the side effect and the idempotency check.
"""

import json
import logging
import os

import azure.functions as func
from azure.core.exceptions import ResourceExistsError
from azure.data.tables import TableClient
from azure.identity import ManagedIdentityCredential

app = func.FunctionApp()

charges = TableClient(
    endpoint=os.environ["TABLE_ENDPOINT"],
    table_name=os.environ["TABLE_NAME"],
    credential=ManagedIdentityCredential(client_id=os.environ["AZURE_CLIENT_ID"]),
)


@app.service_bus_topic_trigger(arg_name="msg", topic_name="%TOPIC_NAME%",
                               subscription_name="%SUBSCRIPTION_NAME%", connection="ServiceBusConnection")
def billing(msg: func.ServiceBusMessage) -> None:
    event = json.loads(msg.get_body())
    if (event["type"], event["version"]) != ("order.created", 1):
        # Retried, then dead-lettered: an event this consumer does not understand is visible, never lost.
        raise ValueError(f"unsupported event {event['type']} v{event['version']}")

    data = event["data"]
    try:
        charges.create_entity({
            "PartitionKey": data["order_id"],
            "RowKey": event["id"],
            "customer_id": data["customer_id"],
            "amount_cents": data["amount_cents"],
            "currency": data["currency"],
        })
    except ResourceExistsError:
        logging.info("event %s already billed, skipped", event["id"])
        return
    logging.info("billed order %s: %s %s", data["order_id"], data["amount_cents"], data["currency"])
