"""Webhook receiver behind API Gateway (HTTP API, payload format 2.0).

Verifies the Standard Webhooks signature over the raw body, stores the raw event in the DynamoDB inbox (one
item per provider and event ID) and sends a reference to it to SQS. No business logic: it answers in
milliseconds so the provider never times out and retries.
"""

import base64
import binascii
import hashlib
import hmac
import json
import logging
import os
import time
from datetime import datetime, timezone

import boto3
from botocore.exceptions import ClientError

LOG = logging.getLogger()
LOG.setLevel(logging.INFO)

DYNAMODB = boto3.client("dynamodb")
SQS = boto3.client("sqs")
SECRETS = boto3.client("secretsmanager")

TABLE_NAME = os.environ["TABLE_NAME"]
QUEUE_URL = os.environ["QUEUE_URL"]
SIGNING_SECRET_ARNS = json.loads(os.environ["SIGNING_SECRET_ARNS"])  # provider → secret ARN
TOLERANCE_SECONDS = int(os.environ.get("SIGNATURE_TOLERANCE_SECONDS", "300"))
RETENTION_SECONDS = int(os.environ["INBOX_RETENTION_DAYS"]) * 86400
MAX_BODY_BYTES = int(os.environ.get("MAX_BODY_BYTES", "262144"))
SECRET_CACHE_SECONDS = 300

_keys_cache: dict[str, tuple[float, list[bytes]]] = {}


def _response(status: int, body: dict) -> dict:
    return {"statusCode": status, "headers": {"content-type": "application/json"}, "body": json.dumps(body)}


def _signing_keys(provider: str) -> list[bytes]:
    """Every secret in the provider's value is accepted: the first is current, the rest are kept during a
    rotation so events signed with the previous secret are not rejected."""
    cached = _keys_cache.get(provider)
    if cached and cached[0] > time.monotonic():
        return cached[1]
    value = SECRETS.get_secret_value(SecretId=SIGNING_SECRET_ARNS[provider])["SecretString"]
    keys = []
    for secret in value.split():
        try:
            keys.append(base64.b64decode(secret[6:], validate=True) if secret.startswith("whsec_") else secret.encode())
        except binascii.Error:
            LOG.error("malformed whsec_ secret ignored", extra={"provider": provider})
    _keys_cache[provider] = (time.monotonic() + SECRET_CACHE_SECONDS, keys)
    return keys


def verify(keys: list[bytes], msg_id: str, timestamp: str, body: bytes, signatures: str, now: float) -> str | None:
    """Returns why the request is rejected, or None when it carries a valid, fresh signature."""
    try:
        sent_at = int(timestamp)
    except (TypeError, ValueError):
        return "invalid webhook-timestamp"
    if abs(now - sent_at) > TOLERANCE_SECONDS:
        return "webhook-timestamp outside the allowed window"  # a valid signature replayed later stops here
    signed = f"{msg_id}.{timestamp}.".encode() + body
    expected = [base64.b64encode(hmac.new(key, signed, hashlib.sha256).digest()) for key in keys]
    for candidate in signatures.split():
        version, _, signature = candidate.partition(",")
        if version == "v1" and any(hmac.compare_digest(signature.encode(), e) for e in expected):
            return None
    return "no valid signature"


def _enqueue(pk: str, provider: str, event_id: str) -> None:
    SQS.send_message(QueueUrl=QUEUE_URL, MessageBody=json.dumps({"provider": provider, "event_id": event_id}))
    try:
        DYNAMODB.update_item(
            TableName=TABLE_NAME,
            Key={"pk": {"S": pk}},
            UpdateExpression="SET #s = :enqueued, enqueued_at = :now",
            ConditionExpression="#s = :received",  # the processor may already have marked it processed
            ExpressionAttributeNames={"#s": "status"},
            ExpressionAttributeValues={
                ":enqueued": {"S": "enqueued"},
                ":received": {"S": "received"},
                ":now": {"S": datetime.now(timezone.utc).isoformat()},
            },
        )
    except ClientError as err:
        if err.response["Error"]["Code"] != "ConditionalCheckFailedException":
            raise


def handler(event: dict, _context: object) -> dict:
    # One route per provider ("POST /webhooks/<provider>"), so the matched route names the provider.
    provider = event.get("routeKey", "").rpartition("/")[2]
    if provider not in SIGNING_SECRET_ARNS:
        return _response(404, {"error": "unknown provider"})

    raw = event.get("body") or ""
    # HMAC over the bytes the provider sent: API Gateway base64-encodes non-text bodies.
    body = base64.b64decode(raw) if event.get("isBase64Encoded") else raw.encode()
    if len(body) > MAX_BODY_BYTES:
        return _response(413, {"error": "body too large"})

    headers = event.get("headers") or {}  # HTTP API lower-cases header names
    msg_id = headers.get("webhook-id", "")
    if not msg_id or len(msg_id) > 256:
        return _response(401, {"error": "missing webhook-id"})

    now = time.time()
    try:
        reason = verify(_signing_keys(provider), msg_id, headers.get("webhook-timestamp", ""), body,
                        headers.get("webhook-signature", ""), now)
    except ClientError:
        LOG.exception("signing secret unavailable", extra={"provider": provider})
        return _response(500, {"error": "try again later"})
    if reason:
        LOG.warning("webhook rejected", extra={"provider": provider, "event_id": msg_id, "reason": reason})
        return _response(401, {"error": reason})

    pk = f"{provider}#{msg_id}"
    try:
        try:
            DYNAMODB.put_item(
                TableName=TABLE_NAME,
                Item={
                    "pk": {"S": pk},
                    "provider": {"S": provider},
                    "event_id": {"S": msg_id},
                    "received_at": {"S": datetime.now(timezone.utc).isoformat()},
                    "content_type": {"S": headers.get("content-type", "")},
                    "body": {"B": body},
                    "status": {"S": "received"},
                    "expires_at": {"N": str(int(now) + RETENTION_SECONDS)},  # DynamoDB TTL
                },
                ConditionExpression="attribute_not_exists(pk)",
                ReturnValuesOnConditionCheckFailure="ALL_OLD",
            )
        except ClientError as err:
            if err.response["Error"]["Code"] != "ConditionalCheckFailedException":
                raise
            # Redelivery. If an earlier delivery stored it but failed to enqueue, this retry closes the gap.
            if err.response.get("Item", {}).get("status", {}).get("S") == "received":
                _enqueue(pk, provider, msg_id)
            LOG.info("duplicate webhook", extra={"provider": provider, "event_id": msg_id})
            return _response(200, {"status": "duplicate"})

        _enqueue(pk, provider, msg_id)
    except ClientError:
        # 5xx makes the provider retry; the inbox item (if written) turns the retry into a re-enqueue.
        LOG.exception("store or enqueue failed", extra={"provider": provider, "event_id": msg_id})
        return _response(500, {"error": "try again later"})

    LOG.info("webhook accepted", extra={"provider": provider, "event_id": msg_id})
    return _response(202, {"status": "accepted"})
