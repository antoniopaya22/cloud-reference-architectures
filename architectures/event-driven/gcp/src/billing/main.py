"""Billing consumer: Pub/Sub push, records one charge per order.created event.

Idempotent: the charge document id IS the envelope `id`, and create() fails if it exists, so a
redelivered or republished event never charges twice. The write is the side effect.
"""

import base64
import json
import os

import functions_framework
from google.api_core.exceptions import AlreadyExists
from google.cloud import firestore

CHARGES = firestore.Client(database=os.environ["FIRESTORE_DATABASE"]).collection("charges")
HANDLED = {("order.created", 1)}  # (type, version) this consumer understands


def _log(severity: str, message: str, **fields: object) -> None:
    print(json.dumps({"severity": severity, "message": message, **fields}), flush=True)


@functions_framework.http
def handle(request):
    message = (request.get_json(silent=True) or {}).get("message") or {}
    try:
        event = json.loads(base64.b64decode(message["data"]))
        event_id, data = event["id"], event["data"]
    except (KeyError, TypeError, ValueError):
        _log("ERROR", "unreadable message", message_id=message.get("messageId"))
        return ("unreadable message", 400)  # retried, then dead-lettered for a human to look at

    if (event.get("type"), event.get("version")) not in HANDLED:
        _log("INFO", "ignored", event_id=event_id, type=event.get("type"), version=event.get("version"))
        return ("", 204)

    try:
        CHARGES.document(event_id).create(
            {
                "order_id": data["order_id"],
                "customer_id": data["customer_id"],
                "amount_cents": data["amount_cents"],
                "currency": data["currency"],
                "charged_at": firestore.SERVER_TIMESTAMP,
            }
        )
    except AlreadyExists:
        _log("INFO", "duplicate, already charged", event_id=event_id)
        return ("", 204)

    _log("INFO", "charge recorded", event_id=event_id, order_id=data["order_id"])
    return ("", 204)
