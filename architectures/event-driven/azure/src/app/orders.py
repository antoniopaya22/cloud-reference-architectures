"""Orders service: POST /orders writes the order and its order.created event in ONE transaction.

If the transaction rolls back, the event never existed; if it commits, the relay will publish it.
"""

import json
import re
import uuid
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from psycopg.types.json import Jsonb

from db import connect


def create_order(customer_id: str, amount_cents: int, currency: str) -> dict:
    order_id = str(uuid.uuid4())
    event = {
        "id": str(uuid.uuid4()),  # dedup key for every consumer; stays the same on every resend
        "type": "order.created",
        "version": 1,
        "source": "orders",
        "occurred_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "key": order_id,  # per-entity ordering key
        "data": {"order_id": order_id, "customer_id": customer_id, "amount_cents": amount_cents, "currency": currency},
    }
    with connect() as conn, conn.transaction():
        conn.execute(
            "INSERT INTO orders (id, customer_id, amount_cents, currency) VALUES (%s, %s, %s, %s)",
            (order_id, customer_id, amount_cents, currency),
        )
        conn.execute(
            "INSERT INTO outbox (event_id, event_type, event_version, aggregate_id, payload) VALUES (%s, %s, %s, %s, %s)",
            (event["id"], event["type"], event["version"], order_id, Jsonb(event)),
        )
    return event


class Handler(BaseHTTPRequestHandler):
    def _reply(self, status: int, body: dict) -> None:
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self) -> None:
        if self.path == "/healthz":
            return self._reply(200, {"status": "ok"})
        self._reply(404, {"error": "not found"})

    def do_POST(self) -> None:
        if self.path != "/orders":
            return self._reply(404, {"error": "not found"})
        try:
            body = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
            customer_id, amount, currency = body["customer_id"], body["amount_cents"], body.get("currency", "EUR")
            if not (isinstance(customer_id, str) and customer_id and isinstance(amount, int) and amount > 0
                    and isinstance(currency, str) and re.fullmatch(r"[A-Z]{3}", currency)):
                raise ValueError
        except (ValueError, KeyError, TypeError):
            return self._reply(400, {"error": "expected customer_id (string), amount_cents (int > 0), currency (ISO 4217)"})
        event = create_order(customer_id, amount, currency)
        self._reply(201, {"order_id": event["key"], "event_id": event["id"]})


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
