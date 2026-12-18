"""Upload API: hands out short-lived presigned PUT URLs for keys it chooses, and reports status.

It never sees the file bytes. Its S3 key can only write to `incoming`; Garage has no bucket notifications,
so the client calls /confirm after uploading and the worker takes it from there.
"""

import os
import re
import uuid
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone

import boto3
import psycopg
from botocore.config import Config
from fastapi import FastAPI, HTTPException, Request, Response
from psycopg.rows import dict_row
from pydantic import BaseModel, Field

ALLOWED_TYPES = {"application/pdf", "image/png", "image/jpeg", "image/tiff"}
MAX_BYTES = int(os.environ.get("MAX_UPLOAD_MB", "20")) * 1024 * 1024
URL_TTL = int(os.environ.get("UPLOAD_URL_TTL_SECONDS", "300"))
PENDING_TTL = timedelta(hours=int(os.environ.get("PENDING_TTL_HOURS", "24")))
BUCKET = os.environ.get("INCOMING_BUCKET", "incoming")
IDENTITY_HEADER = os.environ.get("IDENTITY_HEADER", "")

_key_id, _secret = open(os.environ["S3_KEY_FILE"]).read().strip().split(":", 1)
# Signed against the public endpoint (Caddy → Garage): the Host header is part of the signature.
S3 = boto3.client(
    "s3",
    endpoint_url=os.environ["S3_PUBLIC_URL"],
    region_name=os.environ.get("S3_REGION", "garage"),
    aws_access_key_id=_key_id,
    aws_secret_access_key=_secret,
    config=Config(signature_version="s3v4", s3={"addressing_style": "path"}),
)
DSN = (
    f"host={os.environ['DB_HOST']} dbname={os.environ['DB_NAME']} user={os.environ['DB_USER']} "
    f"password={open(os.environ['DB_PASSWORD_FILE']).read().strip()} connect_timeout=5"
)

app = FastAPI(title="file-processing upload API", docs_url=None, redoc_url=None)


@contextmanager
def db():
    with psycopg.connect(DSN, row_factory=dict_row) as conn:
        yield conn


def tenant_of(request: Request) -> str:
    """Caller id from the authenticating proxy's header, or a shared "public" tenant without one."""
    raw = request.headers.get(IDENTITY_HEADER, "") if IDENTITY_HEADER else ""
    return re.sub(r"[^A-Za-z0-9_-]", "-", raw)[:64] or "public"


class UploadRequest(BaseModel):
    filename: str = Field(min_length=1, max_length=255)
    content_type: str
    size: int = Field(gt=0)


@app.get("/healthz", status_code=204)
def healthz() -> Response:
    return Response(status_code=204)


@app.post("/uploads", status_code=201)
def create_upload(body: UploadRequest, request: Request) -> dict:
    if body.content_type not in ALLOWED_TYPES:
        raise HTTPException(400, f"content_type must be one of {sorted(ALLOWED_TYPES)}")
    if body.size > MAX_BYTES:
        raise HTTPException(400, f"size must be at most {MAX_BYTES} bytes")

    file_id = uuid.uuid4()
    key = f"{tenant_of(request)}/{file_id}"
    with db() as conn:
        conn.execute(
            "INSERT INTO files (file_id, tenant, object_key, filename, content_type, declared_size, status, expires_at)"
            " VALUES (%s, %s, %s, %s, %s, %s, 'pending', %s)",
            (file_id, tenant_of(request), key, body.filename, body.content_type, body.size,
             datetime.now(timezone.utc) + PENDING_TTL),
        )
    url = S3.generate_presigned_url(
        "put_object",
        Params={"Bucket": BUCKET, "Key": key, "ContentType": body.content_type},
        ExpiresIn=URL_TTL,
    )
    return {
        "file_id": str(file_id),
        "key": key,
        "upload": {"method": "PUT", "url": url, "headers": {"content-type": body.content_type}},
        "expires_in": URL_TTL,
        "confirm": f"/uploads/{file_id}/confirm",
    }


def _own(conn, file_id: uuid.UUID, request: Request) -> dict:
    row = conn.execute("SELECT * FROM files WHERE file_id = %s", (file_id,)).fetchone()
    if row is None or row["tenant"] != tenant_of(request):
        raise HTTPException(404, "not found")
    return row


@app.post("/uploads/{file_id}/confirm", status_code=202)
def confirm(file_id: uuid.UUID, request: Request) -> dict:
    """Queue the file for scanning. The worker checks that the object exists and its real size."""
    with db() as conn:
        row = _own(conn, file_id, request)
        if row["status"] == "pending":
            conn.execute(
                "UPDATE files SET status = 'uploaded', updated_at = now() WHERE file_id = %s AND status = 'pending'",
                (file_id,),
            )
            return {"file_id": str(file_id), "status": "uploaded"}
        return {"file_id": str(file_id), "status": row["status"]}  # idempotent


@app.get("/uploads/{file_id}")
def status(file_id: uuid.UUID, request: Request) -> dict:
    with db() as conn:
        row = _own(conn, file_id, request)
    return {
        "file_id": str(row["file_id"]),
        "status": row["status"],
        "filename": row["filename"],
        "content_type": row["content_type"],
        "pages": row["pages"],
        "text": row["text"],
        "truncated": row["truncated"],
        "threat": row["threat"],
        "updated_at": row["updated_at"].isoformat(),
    }
