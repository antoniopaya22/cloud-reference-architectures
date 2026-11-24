"""Minimal items API behind API Gateway (HTTP API, payload format 2.0)."""

import json
import os
import uuid

import boto3

TABLE = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])


def _response(status: int, body: object) -> dict:
    return {
        "statusCode": status,
        "headers": {"content-type": "application/json"},
        "body": json.dumps(body),
    }


def handler(event: dict, _context: object) -> dict:
    route = event.get("routeKey", "")

    if route == "GET /items":
        items = TABLE.scan(Limit=50).get("Items", [])
        return _response(200, items)

    if route == "POST /items":
        try:
            payload = json.loads(event.get("body") or "{}")
        except json.JSONDecodeError:
            return _response(400, {"error": "body must be JSON"})
        name = payload.get("name")
        if not isinstance(name, str) or not name.strip():
            return _response(400, {"error": "name is required"})
        item = {"id": str(uuid.uuid4()), "name": name.strip()}
        TABLE.put_item(Item=item, ConditionExpression="attribute_not_exists(id)")
        return _response(201, item)

    if route == "GET /items/{id}":
        item_id = (event.get("pathParameters") or {}).get("id")
        item = TABLE.get_item(Key={"id": item_id}).get("Item")
        return _response(200, item) if item else _response(404, {"error": "not found"})

    return _response(404, {"error": "route not found"})
