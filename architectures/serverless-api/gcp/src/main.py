"""Minimal items API on Cloud Run functions (Python, HTTP trigger).

The function runs as its own service account, which can only use the stack's Firestore database.
Logs are one JSON object per line on stdout, which Cloud Logging parses into structured entries.
"""

import json
import os
import re
import uuid

import functions_framework
from google.api_core.exceptions import AlreadyExists
from google.cloud import firestore

ITEMS = firestore.Client(database=os.environ["FIRESTORE_DATABASE"]).collection("items")
ALLOWED_ORIGINS = {o for o in os.environ.get("ALLOWED_ORIGINS", "").split(",") if o}
ITEM_PATH = re.compile(r"^/items/([A-Za-z0-9-]{1,64})$")


def _log(severity: str, message: str, **fields: object) -> None:
    print(json.dumps({"severity": severity, "message": message, **fields}), flush=True)


def _response(request, status: int, body: object):
    headers = {"content-type": "application/json"}
    origin = request.headers.get("origin")
    if origin and origin in ALLOWED_ORIGINS:
        headers |= {
            "access-control-allow-origin": origin,
            "access-control-allow-methods": "GET, POST",
            "access-control-allow-headers": "content-type, authorization",
            "access-control-max-age": "3600",
            "vary": "origin",
        }
    return ("" if body is None else json.dumps(body), status, headers)


@functions_framework.http
def handle(request):
    path = request.path.rstrip("/") or "/"

    if request.method == "OPTIONS":
        return _response(request, 204, None)

    if path == "/items" and request.method == "GET":
        items = [{"id": d.id, **d.to_dict()} for d in ITEMS.limit(50).stream()]
        return _response(request, 200, items)

    if path == "/items" and request.method == "POST":
        payload = request.get_json(silent=True)
        if not isinstance(payload, dict):
            return _response(request, 400, {"error": "body must be JSON"})
        name = payload.get("name")
        if not isinstance(name, str) or not name.strip():
            return _response(request, 400, {"error": "name is required"})
        item = {"id": str(uuid.uuid4()), "name": name.strip()}
        try:
            ITEMS.document(item["id"]).create({"name": item["name"]})
        except AlreadyExists:
            return _response(request, 409, {"error": "conflict"})
        _log("INFO", "item created", item_id=item["id"])
        return _response(request, 201, item)

    match = ITEM_PATH.match(path)
    if match and request.method == "GET":
        doc = ITEMS.document(match.group(1)).get()
        if not doc.exists:
            return _response(request, 404, {"error": "not found"})
        return _response(request, 200, {"id": doc.id, **doc.to_dict()})

    return _response(request, 404, {"error": "route not found"})
