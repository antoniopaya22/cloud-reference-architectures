"""Upload API on Cloud Run functions: issues V4 signed upload URLs and reports file status.

The API never sees file bytes. It picks the object name (<tenant>/<file_id>), signs a short-lived PUT
for exactly that object with its own service account (IAM signBlob, no key file) and records the file
as "pending" in Firestore. Cloud Run IAM authenticates callers before this code runs; the tenant is the
`sub` of that already-verified ID token.
"""

import base64
import datetime as dt
import json
import os
import re
import uuid

import functions_framework
import google.auth
import google.auth.transport.requests
from google.cloud import firestore, storage

FILES = firestore.Client(database=os.environ["FIRESTORE_DATABASE"]).collection("files")
BUCKET = storage.Client().bucket(os.environ["INCOMING_BUCKET"])
SIGNER = os.environ["SIGNER_EMAIL"]
MAX_BYTES = int(os.environ["MAX_UPLOAD_BYTES"])
URL_TTL = int(os.environ["UPLOAD_URL_TTL"])
PENDING_TTL = dt.timedelta(hours=int(os.environ["PENDING_TTL_HOURS"]))
AUTH_REQUIRED = os.environ.get("AUTH_REQUIRED", "true") == "true"
ALLOWED_ORIGINS = {o for o in os.environ.get("ALLOWED_ORIGINS", "").split(",") if o}
ALLOWED_TYPES = {"application/pdf", "image/png", "image/jpeg", "image/tiff"}
FILE_PATH = re.compile(r"^/uploads/([0-9a-f-]{36})$")
PUBLIC_FIELDS = ("status", "filename", "content_type", "pages", "text", "truncated", "threat", "updated_at")

_credentials, _ = google.auth.default()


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
    return ("" if body is None else json.dumps(body, default=str), status, headers)


def _tenant(request) -> str:
    """Caller id from the ID token Cloud Run has already verified; "public" when the API is open."""
    if not AUTH_REQUIRED:
        return "public"
    token = request.headers.get("authorization", "").removeprefix("Bearer ")
    payload = token.split(".")[1] if token.count(".") == 2 else ""
    claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)) or "{}")
    return re.sub(r"[^A-Za-z0-9_-]", "-", str(claims.get("sub", "")))[:64] or "unknown"


def _create_upload(request, tenant: str):
    body = request.get_json(silent=True)
    if not isinstance(body, dict):
        return _response(request, 400, {"error": "body must be JSON"})
    filename, content_type, size = body.get("filename"), body.get("content_type"), body.get("size")
    if not isinstance(filename, str) or not filename.strip() or len(filename) > 255:
        return _response(request, 400, {"error": "filename is required (max 255 characters)"})
    if content_type not in ALLOWED_TYPES:
        return _response(request, 400, {"error": f"content_type must be one of {sorted(ALLOWED_TYPES)}"})
    if not isinstance(size, int) or not 0 < size <= MAX_BYTES:
        return _response(request, 400, {"error": f"size must be between 1 and {MAX_BYTES} bytes"})

    file_id = str(uuid.uuid4())
    key = f"{tenant}/{file_id}"
    now = dt.datetime.now(dt.timezone.utc)
    FILES.document(file_id).create({
        "tenant": tenant, "key": key, "filename": filename.strip(), "content_type": content_type,
        "status": "pending", "created_at": now, "updated_at": now, "expires_at": now + PENDING_TTL,
    })

    # Content type and size range are part of the signature: the upload must send exactly these headers.
    headers = {"content-type": content_type, "x-goog-content-length-range": f"0,{MAX_BYTES}"}
    _credentials.refresh(google.auth.transport.requests.Request())
    url = BUCKET.blob(key).generate_signed_url(
        version="v4", method="PUT", expiration=dt.timedelta(seconds=URL_TTL), headers=headers,
        service_account_email=SIGNER, access_token=_credentials.token,
    )
    _log("INFO", "upload issued", file_id=file_id, tenant=tenant)
    return _response(request, 201, {
        "file_id": file_id, "key": key, "expires_in": URL_TTL,
        "upload": {"method": "PUT", "url": url, "headers": headers},
    })


def _get_status(request, tenant: str, file_id: str):
    doc = FILES.document(file_id).get()
    record = doc.to_dict() if doc.exists else None
    if not record or record.get("tenant") != tenant:
        return _response(request, 404, {"error": "not found"})
    return _response(request, 200, {"file_id": file_id, **{k: record.get(k) for k in PUBLIC_FIELDS}})


@functions_framework.http
def handle(request):
    if request.method == "OPTIONS":
        return _response(request, 204, None)

    path = request.path.rstrip("/") or "/"
    tenant = _tenant(request)

    if path == "/uploads" and request.method == "POST":
        return _create_upload(request, tenant)

    match = FILE_PATH.match(path)
    if match and request.method == "GET":
        return _get_status(request, tenant, match.group(1))

    return _response(request, 404, {"error": "route not found"})
