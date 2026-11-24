"""Orders service: writes the order and its outbox event in ONE transaction.

If the transaction rolls back, the event never existed; if it commits, the relay will publish it.
POST {"customer_id": "c-1", "amount_cents": 1999, "currency": "EUR"} -> 201 {"order_id", "event_id"}
"""

import datetime
import json
import os
import re
import uuid

import functions_framework
from google.cloud.sql.connector import Connector, IPTypes

# Private IP, TLS and an IAM token as the password: no database password exists.
CONNECTOR = Connector(ip_type=IPTypes.PRIVATE, enable_iam_auth=True, refresh_strategy="lazy")


def _log(severity: str, message: str, **fields: object) -> None:
    print(json.dumps({"severity": severity, "message": message, **fields}), flush=True)


def _connect():
    return CONNECTOR.connect(
        os.environ["DB_INSTANCE"], "pg8000", user=os.environ["DB_USER"], db=os.environ["DB_NAME"]
    )


@functions_framework.http
def handle(request):
    if request.method != "POST":
        return ({"error": "POST an order"}, 405)

    body = request.get_json(silent=True) or {}
    customer_id, amount, currency = body.get("customer_id"), body.get("amount_cents"), body.get("currency")
    if not isinstance(customer_id, str) or not customer_id.strip():
        return ({"error": "customer_id is required"}, 400)
    if not isinstance(amount, int) or isinstance(amount, bool) or amount <= 0:
        return ({"error": "amount_cents must be a positive integer"}, 400)
    if not isinstance(currency, str) or not re.fullmatch(r"[A-Z]{3}", currency):
        return ({"error": "currency must be an ISO 4217 code such as EUR"}, 400)

    order_id = str(uuid.uuid4())
    event = {  # the envelope every consumer receives (see the Pub/Sub schema)
        "id": str(uuid.uuid4()),
        "type": "order.created",
        "version": 1,
        "source": "orders",
        "occurred_at": datetime.datetime.now(datetime.UTC).isoformat(timespec="seconds").replace("+00:00", "Z"),
        "key": order_id,
        "data": {"order_id": order_id, "customer_id": customer_id.strip(), "amount_cents": amount, "currency": currency},
    }

    conn = _connect()
    try:
        cur = conn.cursor()
        cur.execute(
            "INSERT INTO orders (id, customer_id, amount_cents, currency) VALUES (%s::uuid, %s, %s, %s)",
            (order_id, event["data"]["customer_id"], amount, currency),
        )
        cur.execute(
            "INSERT INTO outbox (event_id, event_type, event_version, aggregate_id, payload)"
            " VALUES (%s::uuid, %s, %s, %s, %s::jsonb)",
            (event["id"], event["type"], event["version"], order_id, json.dumps(event)),
        )
        conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()

    _log("INFO", "order created", order_id=order_id, event_id=event["id"])
    return ({"order_id": order_id, "event_id": event["id"]}, 201)
