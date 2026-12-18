"""Notifications consumer: Pub/Sub push, sends one e-mail per order.created event.

Idempotent: a marker document keyed by the envelope `id` is created before sending; a duplicate
finds it and stops. If sending fails, the marker is removed and the error makes Pub/Sub retry.
Without EMAIL_SENDER (or SENDGRID_API_KEY) it only logs what it would send.
"""

import base64
import json
import os
import urllib.request

import functions_framework
from google.api_core.exceptions import AlreadyExists
from google.cloud import firestore

SENT = firestore.Client(database=os.environ["FIRESTORE_DATABASE"]).collection("sent")
SENDER = os.environ.get("EMAIL_SENDER", "")
API_KEY = os.environ.get("SENDGRID_API_KEY", "")
HANDLED = {("order.created", 1)}


def _log(severity: str, message: str, **fields: object) -> None:
    print(json.dumps({"severity": severity, "message": message, **fields}), flush=True)


def _recipient(customer_id: str) -> str | None:
    # Replace with a lookup in your customer service; events carry ids, not personal data.
    return customer_id if "@" in customer_id else None


def _send(to: str, subject: str, text: str) -> None:
    body = {
        "personalizations": [{"to": [{"email": to}]}],
        "from": {"email": SENDER},
        "subject": subject,
        "content": [{"type": "text/plain", "value": text}],
    }
    req = urllib.request.Request(
        "https://api.sendgrid.com/v3/mail/send",
        data=json.dumps(body).encode(),
        headers={"authorization": f"Bearer {API_KEY}", "content-type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=10):
        pass


@functions_framework.http
def handle(request):
    message = (request.get_json(silent=True) or {}).get("message") or {}
    try:
        event = json.loads(base64.b64decode(message["data"]))
        event_id, data = event["id"], event["data"]
    except (KeyError, TypeError, ValueError):
        _log("ERROR", "unreadable message", message_id=message.get("messageId"))
        return ("unreadable message", 400)

    if (event.get("type"), event.get("version")) not in HANDLED:
        _log("INFO", "ignored", event_id=event_id, type=event.get("type"), version=event.get("version"))
        return ("", 204)

    marker = SENT.document(event_id)
    try:
        marker.create({"order_id": data["order_id"], "at": firestore.SERVER_TIMESTAMP})
    except AlreadyExists:
        _log("INFO", "duplicate, already notified", event_id=event_id)
        return ("", 204)

    to = _recipient(data["customer_id"])
    subject = f"Order {data['order_id']} received"
    if not (SENDER and API_KEY and to):
        _log("INFO", "would send e-mail", event_id=event_id, order_id=data["order_id"], subject=subject)
        return ("", 204)

    try:
        _send(to, subject, f"We received your order of {data['amount_cents'] / 100:.2f} {data['currency']}.")
    except Exception:
        marker.delete()  # let the retry send it
        raise
    _log("INFO", "e-mail sent", event_id=event_id, order_id=data["order_id"])
    return ("", 204)
