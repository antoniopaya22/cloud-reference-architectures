"""Orders service: writes the order and its outbox event in ONE transaction.

Invoke with {"customer_id": "c-42", "amount_cents": 1999, "currency": "EUR"}.
If the transaction rolls back, the event never existed; if it commits, the relay will publish it.
"""

import json
import uuid
from datetime import datetime, timezone

from data_api import param, transaction


def handler(event: dict, _context: object) -> dict:
    customer_id = event.get("customer_id")
    amount_cents = event.get("amount_cents")
    currency = event.get("currency", "EUR")
    if not isinstance(customer_id, str) or not isinstance(amount_cents, int) or amount_cents < 0:
        raise ValueError("customer_id (string) and amount_cents (non-negative integer) are required")

    order_id = str(uuid.uuid4())
    envelope = {
        "id": str(uuid.uuid4()),  # the event ID: consumers deduplicate on it
        "type": "order.created",
        "version": 1,
        "source": "orders",
        "occurred_at": datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z"),
        "key": order_id,  # per-order ordering key
        "data": {"order_id": order_id, "customer_id": customer_id, "amount_cents": amount_cents, "currency": currency},
    }

    with transaction() as execute:
        execute(
            "INSERT INTO orders (id, customer_id, amount_cents, currency) VALUES (:id, :customer_id, :amount_cents, :currency)",
            [param("id", order_id, "UUID"), param("customer_id", customer_id),
             param("amount_cents", amount_cents), param("currency", currency)],
        )
        execute(
            "INSERT INTO outbox (event_id, event_type, event_version, aggregate_id, payload) "
            "VALUES (:event_id, :event_type, :event_version, :aggregate_id, :payload)",
            [param("event_id", envelope["id"], "UUID"), param("event_type", envelope["type"]),
             param("event_version", envelope["version"]), param("aggregate_id", order_id),
             param("payload", json.dumps(envelope), "JSON")],
        )

    return {"order_id": order_id, "event_id": envelope["id"]}
