"""Upload API behind API Gateway (HTTP API, payload format 2.0).

POST /uploads       → creates a `pending` record and returns a presigned POST for a key the server chooses.
GET  /uploads/{id}  → status and extracted text of one of the caller's files.

The function never sees file bytes. Its role can only put objects under incoming/ and read/write the table.
"""

import json
import os
import re
import time
import uuid
from decimal import Decimal

import boto3
from botocore.config import Config

BUCKET = os.environ["BUCKET_NAME"]
PREFIX = os.environ["UPLOAD_PREFIX"]  # "incoming/"
MAX_BYTES = int(os.environ["MAX_UPLOAD_BYTES"])
URL_TTL = int(os.environ["UPLOAD_URL_TTL_SECONDS"])
PENDING_TTL = int(os.environ["PENDING_EXPIRY_SECONDS"])
TENANT_CLAIM = os.environ.get("TENANT_CLAIM", "sub")
ALLOWED_TYPES = {"application/pdf", "image/png", "image/jpeg", "image/tiff"}

S3 = boto3.client("s3", config=Config(signature_version="s3v4"))
TABLE = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])
PUBLIC_FIELDS = ("file_id", "status", "filename", "content_type", "pages", "text", "truncated", "threat", "updated_at")


def _number(value: object) -> object:
    if isinstance(value, Decimal):  # DynamoDB returns numbers as Decimal
        return int(value) if value == value.to_integral_value() else float(value)
    raise TypeError(f"not JSON serialisable: {type(value).__name__}")


def _response(status: int, body: object) -> dict:
    return {"statusCode": status, "headers": {"content-type": "application/json"}, "body": json.dumps(body, default=_number)}


def _tenant(event: dict) -> str:
    """Caller id from the verified JWT (when the authorizer is on), otherwise one shared 'public' tenant."""
    claims = event.get("requestContext", {}).get("authorizer", {}).get("jwt", {}).get("claims", {})
    raw = str(claims.get(TENANT_CLAIM) or "public")
    return re.sub(r"[^A-Za-z0-9_-]", "-", raw)[:64]


def create_upload(event: dict) -> dict:
    try:
        body = json.loads(event.get("body") or "{}")
    except json.JSONDecodeError:
        return _response(400, {"error": "body must be JSON"})
    filename, content_type, size = body.get("filename"), body.get("content_type"), body.get("size")
    if not isinstance(filename, str) or not filename.strip() or len(filename) > 255:
        return _response(400, {"error": "filename is required (max 255 characters)"})
    if content_type not in ALLOWED_TYPES:
        return _response(400, {"error": f"content_type must be one of {sorted(ALLOWED_TYPES)}"})
    if not isinstance(size, int) or not 0 < size <= MAX_BYTES:
        return _response(400, {"error": f"size must be between 1 and {MAX_BYTES} bytes"})

    tenant, file_id, now = _tenant(event), str(uuid.uuid4()), int(time.time())
    key = f"{PREFIX}{tenant}/{file_id}"
    TABLE.put_item(
        Item={
            "file_id": file_id,
            "tenant": tenant,
            "key": key,
            "filename": filename.strip(),
            "content_type": content_type,
            "status": "pending",
            "created_at": now,
            "updated_at": now,
            "expires_at": now + PENDING_TTL,  # DynamoDB TTL drops it if nothing is ever uploaded
        },
        ConditionExpression="attribute_not_exists(file_id)",
    )
    # A presigned POST (not PUT) lets S3 enforce the size and the content type server-side.
    post = S3.generate_presigned_post(
        Bucket=BUCKET,
        Key=key,
        Fields={"Content-Type": content_type},
        Conditions=[{"Content-Type": content_type}, ["content-length-range", 1, MAX_BYTES]],
        ExpiresIn=URL_TTL,
    )
    upload = {"method": "POST", "url": post["url"], "fields": post["fields"]}
    return _response(201, {"file_id": file_id, "key": key, "upload": upload, "expires_in": URL_TTL})


def get_upload(event: dict) -> dict:
    file_id = (event.get("pathParameters") or {}).get("id", "")
    item = TABLE.get_item(Key={"file_id": file_id}).get("Item")
    if not item or item.get("tenant") != _tenant(event):
        return _response(404, {"error": "not found"})
    return _response(200, {k: item[k] for k in PUBLIC_FIELDS if k in item})


def handler(event: dict, _context: object) -> dict:
    route = event.get("routeKey", "")
    if route == "POST /uploads":
        return create_upload(event)
    if route == "GET /uploads/{id}":
        return get_upload(event)
    return _response(404, {"error": "route not found"})
