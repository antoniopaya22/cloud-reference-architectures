"""Orders service: POST /orders stores the order and its event in ONE transaction (transactional outbox).

The service never talks to Kafka. If the transaction rolls back, the event never existed; if it commits,
the relay will publish it.
"""

import datetime
import json
import logging
import os
import re
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from psycopg.types.json import Jsonb

from common import db

log = logging.getLogger("orders")
CURRENCY = re.compile(r"^[A-Z]{3}$")


def validate(body: dict) -> str | None:
    if not isinstance(body.get("customer_id"), str) or not body["customer_id"].strip():
        return "customer_id is required"
    amount = body.get("amount_cents")
    if not isinstance(amount, int) or isinstance(amount, bool) or amount <= 0:
        return "amount_cents must be a positive integer"
    if not CURRENCY.match(str(body.get("currency", ""))):
        return "currency must be a three-letter ISO code"
    return None


def create_order(body: dict) -> dict:
    order_id = str(uuid.uuid4())
    data = {
        "order_id": order_id,
        "customer_id": body["customer_id"].strip(),
        "amount_cents": body["amount_cents"],
        "currency": body["currency"],
    }
    event = {  # the envelope every platform of this case uses
        "id": str(uuid.uuid4()),  # consumers deduplicate on this id
        "type": "order.created",
        "version": 1,
        "source": "orders",
        "occurred_at": datetime.datetime.now(datetime.UTC).isoformat(timespec="seconds").replace("+00:00", "Z"),
        "key": order_id,  # partition key: per-order ordering
        "data": data,
    }
    with db() as conn, conn.transaction():
        conn.execute(
            "INSERT INTO orders (id, customer_id, amount_cents, currency) VALUES (%s, %s, %s, %s)",
            (order_id, data["customer_id"], data["amount_cents"], data["currency"]),
        )
        conn.execute(
            "INSERT INTO outbox (event_id, event_type, event_version, aggregate_id, payload)"
            " VALUES (%s, %s, %s, %s, %s)",
            (event["id"], event["type"], event["version"], order_id, Jsonb(event)),
        )
    log.info("order %s stored with event %s", order_id, event["id"])
    return {"order_id": order_id, "event_id": event["id"]}


class Handler(BaseHTTPRequestHandler):
    def _send(self, status: int, body: object) -> None:
        payload = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self) -> None:  # noqa: N802 (http.server naming)
        self._send(200, {"status": "ok"}) if self.path == "/healthz" else self._send(404, {"error": "not found"})

    def do_POST(self) -> None:  # noqa: N802
        if self.path != "/orders":
            return self._send(404, {"error": "not found"})
        try:
            length = min(int(self.headers.get("content-length", 0)), 16_384)
            body = json.loads(self.rfile.read(length) or b"{}")
        except ValueError:
            return self._send(400, {"error": "body must be JSON"})
        if not isinstance(body, dict) or (error := validate(body)):
            return self._send(400, {"error": error or "body must be a JSON object"})
        self._send(201, create_order(body))

    def log_message(self, fmt: str, *args: object) -> None:
        log.debug(fmt, *args)


if __name__ == "__main__":
    port = int(os.environ.get("PORT", "8000"))
    log.info("listening on :%d", port)
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
