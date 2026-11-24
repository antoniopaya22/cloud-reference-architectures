"""Minimal items API on Azure Functions (Python v2 programming model) behind API Management.

Authentication happens before this code runs: App Service authentication only lets through
Entra ID tokens issued to API Management's identity. Cosmos DB is reached with the function's
user-assigned managed identity; the account has key authentication disabled.
"""

import json
import logging
import os
import uuid

import azure.functions as func
from azure.cosmos import CosmosClient, exceptions
from azure.identity import ManagedIdentityCredential

app = func.FunctionApp(http_auth_level=func.AuthLevel.ANONYMOUS)

_credential = ManagedIdentityCredential(client_id=os.environ["AZURE_CLIENT_ID"])
CONTAINER = (
    CosmosClient(os.environ["COSMOS_ENDPOINT"], credential=_credential)
    .get_database_client(os.environ["COSMOS_DATABASE"])
    .get_container_client(os.environ["COSMOS_CONTAINER"])
)


def _response(status: int, body: object) -> func.HttpResponse:
    return func.HttpResponse(json.dumps(body), status_code=status, mimetype="application/json")


def _public(item: dict) -> dict:
    return {"id": item["id"], "name": item["name"]}


@app.route(route="items", methods=["GET"])
def list_items(req: func.HttpRequest) -> func.HttpResponse:
    items = CONTAINER.query_items(
        "SELECT TOP 50 c.id, c.name FROM c",
        enable_cross_partition_query=True,
    )
    return _response(200, list(items))


@app.route(route="items", methods=["POST"])
def create_item(req: func.HttpRequest) -> func.HttpResponse:
    try:
        payload = req.get_json()
    except ValueError:
        return _response(400, {"error": "body must be JSON"})
    name = payload.get("name") if isinstance(payload, dict) else None
    if not isinstance(name, str) or not name.strip():
        return _response(400, {"error": "name is required"})
    item = {"id": str(uuid.uuid4()), "name": name.strip()}
    CONTAINER.create_item(item)
    logging.info("created item %s", item["id"])
    return _response(201, item)


@app.route(route="items/{id}", methods=["GET"])
def get_item(req: func.HttpRequest) -> func.HttpResponse:
    item_id = req.route_params.get("id", "")
    try:
        item = CONTAINER.read_item(item=item_id, partition_key=item_id)
    except exceptions.CosmosResourceNotFoundError:
        return _response(404, {"error": "not found"})
    return _response(200, _public(item))
