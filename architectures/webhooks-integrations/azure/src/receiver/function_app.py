"""Webhook receiver on Azure Functions (Python v2 programming model).

POST /webhooks/{provider}: verifies the Standard Webhooks signature (webhook-id, webhook-timestamp,
webhook-signature) over the untouched body bytes with the provider's secret from Key Vault, stores the raw
event in the Cosmos DB inbox (id = event ID, partition key = provider, so a redelivery's create fails with
409), sends {"provider", "event_id"} to the Service Bus queue and answers 202. No business logic here.
Everything authenticates with the app's user-assigned identity; nothing holds a key.
"""

import base64
import hashlib
import hmac
import json
import logging
import os
import threading
import time
from datetime import datetime, timezone
from urllib.parse import quote

import azure.functions as func
from azure.core import MatchConditions
from azure.cosmos import CosmosClient, exceptions
from azure.identity import ManagedIdentityCredential
from azure.keyvault.secrets import SecretClient
from azure.servicebus import ServiceBusClient, ServiceBusMessage

app = func.FunctionApp(http_auth_level=func.AuthLevel.ANONYMOUS)  # the HMAC signature is the authentication

SECRET_NAMES: dict[str, str] = json.loads(os.environ["SIGNING_SECRETS"])  # provider → Key Vault secret name
TOLERANCE = int(os.environ.get("SIGNATURE_TOLERANCE_SECONDS", "300"))
MAX_BODY = int(os.environ.get("MAX_BODY_BYTES", "262144"))
SECRET_CACHE_SECONDS = 300

_credential = ManagedIdentityCredential(client_id=os.environ["AZURE_CLIENT_ID"])
INBOX = (
    CosmosClient(os.environ["COSMOS_ENDPOINT"], credential=_credential)
    .get_database_client(os.environ["COSMOS_DATABASE"])
    .get_container_client(os.environ["COSMOS_CONTAINER"])
)
SECRETS = SecretClient(vault_url=os.environ["KEY_VAULT_URI"], credential=_credential)
SENDER = ServiceBusClient(os.environ["SERVICEBUS_NAMESPACE"], credential=_credential).get_queue_sender(
    os.environ["QUEUE_NAME"]
)
_send_lock = threading.Lock()
_secret_cache: dict[str, tuple[float, list[bytes]]] = {}


def _response(status: int, body: object) -> func.HttpResponse:
    return func.HttpResponse(json.dumps(body), status_code=status, mimetype="application/json")


def _keys(provider: str) -> list[bytes]:
    """The provider's secrets (current first, then any still accepted during a rotation), cached briefly."""
    cached = _secret_cache.get(provider)
    if cached and time.monotonic() - cached[0] < SECRET_CACHE_SECONDS:
        return cached[1]
    value = SECRETS.get_secret(SECRET_NAMES[provider]).value or ""
    keys = [
        base64.b64decode(s.removeprefix("whsec_")) if s.startswith("whsec_") else s.encode()
        for s in value.split()
    ]
    _secret_cache[provider] = (time.monotonic(), keys)
    return keys


def _verified(provider: str, msg_id: str, timestamp: str, signatures: str, body: bytes) -> bool:
    signed = f"{msg_id}.{timestamp}.".encode() + body
    expected = [base64.b64encode(hmac.new(k, signed, hashlib.sha256).digest()) for k in _keys(provider)]
    for candidate in signatures.split():
        version, _, sig = candidate.partition(",")
        if version == "v1" and any(hmac.compare_digest(sig.encode(), e) for e in expected):
            return True
    return False


def _enqueue(provider: str, event_id: str) -> None:
    message = ServiceBusMessage(
        json.dumps({"provider": provider, "event_id": event_id}),
        message_id=f"{provider}:{event_id}",  # duplicate detection drops a resend within its window
        content_type="application/json",
    )
    with _send_lock:  # one AMQP link shared by concurrent requests of this instance
        SENDER.send_messages(message)


def _mark_enqueued(item: dict) -> None:
    item["status"] = "enqueued"
    item["enqueued_at"] = datetime.now(timezone.utc).isoformat()
    try:
        INBOX.replace_item(item["id"], item, etag=item["_etag"], match_condition=MatchConditions.IfNotModified)
    except exceptions.CosmosAccessConditionFailedError:
        pass  # the processor got there first and marked it processed


@app.route(route="webhooks/{provider}", methods=["POST"])
def receive(req: func.HttpRequest) -> func.HttpResponse:
    provider = req.route_params.get("provider", "")
    if provider not in SECRET_NAMES:
        return _response(404, {"error": "unknown provider"})

    body = req.get_body()  # raw bytes, before anything parses them: the HMAC is over exactly these
    if len(body) > MAX_BODY:
        return _response(413, {"error": "body too large"})

    msg_id = req.headers.get("webhook-id", "")
    timestamp = req.headers.get("webhook-timestamp", "")
    signatures = req.headers.get("webhook-signature", "")
    if not (msg_id and timestamp.isdigit() and signatures):
        return _response(401, {"error": "missing signature headers"})
    if abs(time.time() - int(timestamp)) > TOLERANCE:
        return _response(401, {"error": "timestamp outside the allowed window"})
    if not _verified(provider, msg_id, timestamp, signatures, body):
        return _response(401, {"error": "invalid signature"})

    item_id = quote(msg_id, safe="")  # Cosmos DB ids cannot contain / \ ? #
    try:
        item = INBOX.create_item({
            "id": item_id,
            "provider": provider,
            "event_id": msg_id,
            "received_at": datetime.now(timezone.utc).isoformat(),
            "content_type": req.headers.get("content-type", ""),
            "body_b64": base64.b64encode(body).decode(),
            "status": "received",
        })
    except exceptions.CosmosResourceExistsError:
        # A redelivery. If an earlier delivery stored it but failed to enqueue, this retry closes the gap.
        item = INBOX.read_item(item_id, partition_key=provider)
        if item.get("status") == "received":
            _enqueue(provider, msg_id)
            _mark_enqueued(item)
        logging.info("duplicate provider=%s event_id=%s status=%s", provider, msg_id, item.get("status"))
        return _response(200, {"status": "duplicate"})

    _enqueue(provider, msg_id)  # an exception here answers 500: the provider retries, the duplicate path enqueues
    _mark_enqueued(item)
    logging.info("accepted provider=%s event_id=%s", provider, msg_id)
    return _response(202, {"status": "accepted"})
