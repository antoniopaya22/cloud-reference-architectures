"""Worker: claims confirmed uploads from PostgreSQL, scans them with clamd and runs OCR on clean files only.

Scanning is the gate: an object leaves `incoming` either to `quarantine` (infected, or anything that could not
be scanned or does not match its declared type) or to `clean`, and OCR only ever reads from `clean`.
Jobs are claimed with SKIP LOCKED, so several workers can share the queue; a crashed job is retried after
STALE_MINUTES and a job that keeps failing ends as `failed` after MAX_ATTEMPTS.
"""

import json
import os
import pathlib
import socket
import struct
import subprocess
import tempfile
import time

import boto3
import psycopg
from botocore.config import Config
from botocore.exceptions import ClientError
from psycopg.rows import dict_row

INCOMING = os.environ.get("INCOMING_BUCKET", "incoming")
CLEAN = os.environ.get("CLEAN_BUCKET", "clean")
QUARANTINE = os.environ.get("QUARANTINE_BUCKET", "quarantine")
MAX_BYTES = int(os.environ.get("MAX_UPLOAD_MB", "20")) * 1024 * 1024
OCR_LANG = os.environ.get("OCR_LANG", "eng")
OCR_MAX_PAGES = int(os.environ.get("OCR_MAX_PAGES", "20"))
MAX_TEXT = 30_000
MAX_ATTEMPTS = 3
STALE_MINUTES = 15
HEARTBEAT = pathlib.Path("/tmp/heartbeat")

MAGIC = {
    "application/pdf": (b"%PDF-",),
    "image/png": (b"\x89PNG\r\n\x1a\n",),
    "image/jpeg": (b"\xff\xd8\xff",),
    "image/tiff": (b"II*\x00", b"MM\x00*"),
}

_key_id, _secret = open(os.environ["S3_KEY_FILE"]).read().strip().split(":", 1)
S3 = boto3.client(
    "s3",
    endpoint_url=os.environ["S3_ENDPOINT"],
    region_name=os.environ.get("S3_REGION", "garage"),
    aws_access_key_id=_key_id,
    aws_secret_access_key=_secret,
    config=Config(s3={"addressing_style": "path"}, retries={"max_attempts": 5}),
)
DSN = (
    f"host={os.environ['DB_HOST']} dbname={os.environ['DB_NAME']} user={os.environ['DB_USER']} "
    f"password={open(os.environ['DB_PASSWORD_FILE']).read().strip()} connect_timeout=5"
)

CLAIM = f"""
UPDATE files SET status = 'processing', attempts = attempts + 1, updated_at = now()
WHERE file_id = (
  SELECT file_id FROM files
  WHERE status = 'uploaded'
     OR (status = 'processing' AND updated_at < now() - interval '{STALE_MINUTES} minutes')
  ORDER BY updated_at
  LIMIT 1
  FOR UPDATE SKIP LOCKED
)
RETURNING *
"""


def log(message: str, **fields: object) -> None:
    print(json.dumps({"message": message, **fields}, default=str), flush=True)


def finish(conn, file_id, status: str, **fields: object) -> None:
    cols = ", ".join(f"{k} = %({k})s" for k in fields)
    conn.execute(
        f"UPDATE files SET status = %(status)s, updated_at = now(){', ' + cols if cols else ''} WHERE file_id = %(id)s",
        {"status": status, "id": file_id, **fields},
    )
    log("file " + status, file_id=file_id, **{k: v for k, v in fields.items() if k != "text"})


def head(bucket: str, key: str) -> dict | None:
    try:
        return S3.head_object(Bucket=bucket, Key=key)
    except ClientError as err:
        if err.response["Error"]["Code"] in ("404", "NoSuchKey", "NotFound"):
            return None
        raise


def move(src_bucket: str, key: str, dst_bucket: str, dst_key: str) -> None:
    S3.copy_object(Bucket=dst_bucket, Key=dst_key, CopySource={"Bucket": src_bucket, "Key": key})
    S3.delete_object(Bucket=src_bucket, Key=key)


def scan(key: str) -> tuple[str, bytes]:
    """Stream the object to clamd (INSTREAM). Returns clamd's verdict and the first bytes of the file."""
    body = S3.get_object(Bucket=INCOMING, Key=key)["Body"]
    first = b""
    with socket.create_connection((os.environ["CLAMD_HOST"], int(os.environ["CLAMD_PORT"])), timeout=120) as sock:
        sock.sendall(b"zINSTREAM\0")
        for chunk in body.iter_chunks(chunk_size=64 * 1024):
            if not first:
                first = chunk[:16]
            sock.sendall(struct.pack("!L", len(chunk)) + chunk)
        sock.sendall(struct.pack("!L", 0))
        reply = b""
        while not reply.endswith(b"\0"):
            data = sock.recv(4096)
            if not data:
                break
            reply += data
    return reply.rstrip(b"\0").decode(errors="replace"), first


def ocr(key: str, content_type: str) -> tuple[str, int]:
    with tempfile.TemporaryDirectory() as tmp:
        src = pathlib.Path(tmp, "src")
        S3.download_file(CLEAN, key, str(src))
        if content_type == "application/pdf":
            subprocess.run(["pdftoppm", "-r", "200", "-gray", "-png", "-l", str(OCR_MAX_PAGES), str(src),
                            f"{tmp}/page"], check=True, timeout=600)
            images = sorted(pathlib.Path(tmp).glob("page*.png"))
        else:
            images = [src]  # multi-page TIFF is handled by tesseract itself
        texts = [
            subprocess.run(["tesseract", str(img), "-", "-l", OCR_LANG], check=True, capture_output=True,
                           text=True, timeout=300).stdout
            for img in images
        ]
    text = "\n".join(texts)
    pages = len(images) if content_type == "application/pdf" else max(1, text.count("\f"))
    return text.replace("\f", "\n").strip(), pages


def process(conn, job: dict) -> None:
    file_id, key = job["file_id"], job["object_key"]

    if job["attempts"] > MAX_ATTEMPTS:
        finish(conn, file_id, "failed", error=f"gave up after {MAX_ATTEMPTS} attempts")
        return

    obj = head(INCOMING, key)
    if obj is None:
        if head(CLEAN, key) is not None:  # moved by an earlier attempt that died before OCR finished
            run_ocr(conn, job)
            return
        # Confirmed before the upload finished (or never uploaded): back to pending, the client can confirm again.
        finish(conn, file_id, "pending", error="object not found in incoming")
        return

    etag = obj["ETag"].strip('"')
    size = obj["ContentLength"]
    if size > MAX_BYTES or size != job["declared_size"]:
        move(INCOMING, key, QUARANTINE, f"review/{key}")
        finish(conn, file_id, "review", etag=etag, error=f"size {size} does not match the declared {job['declared_size']}")
        return

    verdict, first = scan(key)
    if verdict.endswith("FOUND"):
        threat = verdict.removeprefix("stream: ").removesuffix(" FOUND")
        move(INCOMING, key, QUARANTINE, f"malware/{key}")
        finish(conn, file_id, "rejected", etag=etag, threat=threat)
        return
    if verdict != "stream: OK":
        # No verdict is not a clean verdict: too large, encrypted archive, clamd error …
        move(INCOMING, key, QUARANTINE, f"review/{key}")
        finish(conn, file_id, "review", etag=etag, error=f"scan: {verdict}")
        return
    if not first.startswith(MAGIC[job["content_type"]]):
        move(INCOMING, key, QUARANTINE, f"review/{key}")
        finish(conn, file_id, "review", etag=etag, error="content does not match the declared type")
        return

    move(INCOMING, key, CLEAN, key)
    conn.execute("UPDATE files SET etag = %s, updated_at = now() WHERE file_id = %s", (etag, file_id))
    log("file clean", file_id=file_id, etag=etag)
    run_ocr(conn, job)


def run_ocr(conn, job: dict) -> None:
    text, pages = ocr(job["object_key"], job["content_type"])
    finish(conn, job["file_id"], "done", pages=pages, text=text[:MAX_TEXT], truncated=len(text) > MAX_TEXT, error=None)


def expire_pending(conn) -> None:
    """Upload URLs that were never used: the records expire; any object left behind expires by lifecycle."""
    n = conn.execute(
        "UPDATE files SET status = 'expired', updated_at = now() WHERE status = 'pending' AND expires_at < now()"
    ).rowcount
    if n:
        log("expired pending uploads", count=n)


def main() -> None:
    log("worker started")
    last_janitor = 0.0
    while True:
        HEARTBEAT.touch()
        try:
            with psycopg.connect(DSN, row_factory=dict_row, autocommit=True) as conn:
                if time.monotonic() - last_janitor > 60:
                    expire_pending(conn)
                    last_janitor = time.monotonic()
                job = conn.execute(CLAIM).fetchone()
                if job is None:
                    time.sleep(2)
                    continue
                try:
                    process(conn, job)
                except Exception as err:  # retried after STALE_MINUTES, up to MAX_ATTEMPTS
                    log("job error", file_id=job["file_id"], error=repr(err))
                    conn.execute("UPDATE files SET error = %s WHERE file_id = %s", (repr(err)[:500], job["file_id"]))
        except psycopg.OperationalError as err:
            log("database unavailable", error=str(err))
            time.sleep(5)


if __name__ == "__main__":
    main()
