"""Upload API on Azure Functions: issues short-lived upload URLs and reports file status.

The API never sees the file bytes. For each upload it picks the blob name (<tenant>/<file id>), records the
file as `pending` and returns a user delegation SAS (signed with Entra ID, create-only, one blob, HTTPS
only). The function's identity can only create blobs in the incoming container, so the SAS cannot do more.
"""

import json
import os
import re
import uuid
from datetime import datetime, timedelta, timezone

import azure.functions as func
from azure.core.exceptions import ResourceNotFoundError
from azure.data.tables import TableClient
from azure.identity import ManagedIdentityCredential
from azure.storage.blob import BlobSasPermissions, BlobServiceClient, generate_blob_sas

app = func.FunctionApp(http_auth_level=func.AuthLevel.ANONYMOUS)

_credential = ManagedIdentityCredential(client_id=os.environ["AZURE_CLIENT_ID"])
BLOBS = BlobServiceClient(os.environ["UPLOADS_BLOB_URL"], credential=_credential)
TABLE = TableClient(os.environ["FILES_TABLE_URL"], os.environ["FILES_TABLE"], credential=_credential)

ACCOUNT = os.environ["UPLOADS_ACCOUNT_NAME"]
CONTAINER = os.environ["INCOMING_CONTAINER"]
ALLOWED_TYPES = set(os.environ["ALLOWED_CONTENT_TYPES"].split(","))
MAX_BYTES = int(os.environ["MAX_UPLOAD_MB"]) * 1024 * 1024
TTL = int(os.environ["UPLOAD_URL_TTL_SECONDS"])
AUTH_ENABLED = os.environ.get("AUTH_ENABLED") == "true"
FILE_ID = re.compile(r"^[0-9a-f]{32}$")

_delegation_key = {"key": None, "expires": datetime.min.replace(tzinfo=timezone.utc)}


def _response(status: int, body: object) -> func.HttpResponse:
    return func.HttpResponse(json.dumps(body), status_code=status, mimetype="application/json")


def _tenant(req: func.HttpRequest) -> str | None:
    """Blob prefix of the caller. With App Service authentication on, the platform validates the token and
    sets X-MS-CLIENT-PRINCIPAL-ID (and strips any value the client sent); without it everyone is "public"."""
    if not AUTH_ENABLED:
        return "public"
    principal = req.headers.get("x-ms-client-principal-id", "")
    return re.sub(r"[^A-Za-z0-9_-]", "-", principal)[:64] or None


def _user_delegation_key(now: datetime):
    """One delegation key per instance and hour instead of one per request."""
    if _delegation_key["expires"] - now < timedelta(seconds=TTL + 60):
        expires = now + timedelta(hours=1)
        _delegation_key["key"] = BLOBS.get_user_delegation_key(now - timedelta(minutes=5), expires)
        _delegation_key["expires"] = expires
    return _delegation_key["key"]


@app.route(route="uploads", methods=["POST"])
def create_upload(req: func.HttpRequest) -> func.HttpResponse:
    tenant = _tenant(req)
    if tenant is None:
        return _response(401, {"error": "unauthenticated"})
    try:
        payload = req.get_json()
    except ValueError:
        return _response(400, {"error": "body must be JSON"})
    if not isinstance(payload, dict):
        return _response(400, {"error": "body must be a JSON object"})

    filename, content_type, size = payload.get("filename"), payload.get("content_type"), payload.get("size")
    if not isinstance(filename, str) or not 0 < len(filename.strip()) <= 255:
        return _response(400, {"error": "filename is required (max 255 characters)"})
    if content_type not in ALLOWED_TYPES:
        return _response(400, {"error": f"content_type must be one of {sorted(ALLOWED_TYPES)}"})
    if not isinstance(size, int) or not 0 < size <= MAX_BYTES:
        return _response(400, {"error": f"size must be between 1 and {MAX_BYTES} bytes"})

    file_id = uuid.uuid4().hex
    key = f"{tenant}/{file_id}"
    now = datetime.now(timezone.utc)
    expires = now + timedelta(seconds=TTL)

    TABLE.create_entity({
        "PartitionKey": tenant,
        "RowKey": file_id,
        "key": key,
        "filename": filename.strip(),
        "content_type": content_type,
        "size": size,
        "status": "pending",
        "created_at": now.isoformat(),
        "updated_at": now.isoformat(),
        "expires_at": expires.isoformat(),
    })

    sas = generate_blob_sas(
        account_name=ACCOUNT,
        container_name=CONTAINER,
        blob_name=key,
        user_delegation_key=_user_delegation_key(now),
        permission=BlobSasPermissions(create=True),  # new blob only: no read, no overwrite
        start=now - timedelta(minutes=1),
        expiry=expires,
        protocol="https",
    )
    url = f"{BLOBS.url.rstrip('/')}/{CONTAINER}/{key}?{sas}"
    return _response(201, {
        "file_id": file_id,
        "key": key,
        "upload": {
            "method": "PUT",
            "url": url,
            "headers": {"x-ms-blob-type": "BlockBlob", "content-type": content_type},
        },
        "expires_in": TTL,
    })


@app.route(route="uploads/{file_id}", methods=["GET"])
def get_upload(req: func.HttpRequest) -> func.HttpResponse:
    tenant = _tenant(req)
    if tenant is None:
        return _response(401, {"error": "unauthenticated"})
    file_id = req.route_params.get("file_id", "")
    if not FILE_ID.match(file_id):
        return _response(404, {"error": "not found"})
    try:
        # The tenant is the partition key: another tenant's file is simply not found.
        entity = TABLE.get_entity(partition_key=tenant, row_key=file_id)
    except ResourceNotFoundError:
        return _response(404, {"error": "not found"})
    return _response(200, {
        "file_id": file_id,
        "status": entity.get("status"),
        "filename": entity.get("filename"),
        "content_type": entity.get("content_type"),
        "pages": entity.get("pages"),
        "text": entity.get("text"),
        "truncated": entity.get("truncated", False),
        "threat": entity.get("threat"),
        "updated_at": entity.get("updated_at"),
    })
