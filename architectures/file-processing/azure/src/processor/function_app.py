"""Processor on Azure Functions: acts on Defender for Storage verdicts, never on raw uploads.

Event Grid puts each scan result on a storage queue. For every verdict on incoming/<tenant>/<file id>:
  Malicious          → copy to quarantine, delete from incoming, status `rejected`
  Not Scanned/Error  → status `review`; the blob stays in incoming until the lifecycle rule deletes it
  No threats found   → check size and real type, copy to clean, delete from incoming,
                       read the text with Document Intelligence (prebuilt-read), status `done`
Messages are delivered at least once: the record is claimed with optimistic concurrency and skipped when it
is already final for the same blob ETag, so duplicates and retries are harmless.
"""

import io
import json
import logging
import os
import re
from datetime import datetime, timezone
from urllib.parse import unquote, urlparse

import azure.functions as func
from azure.ai.documentintelligence import DocumentIntelligenceClient
from azure.core import MatchConditions
from azure.core.exceptions import ResourceModifiedError, ResourceNotFoundError
from azure.data.tables import TableClient, UpdateMode
from azure.identity import ManagedIdentityCredential
from azure.storage.blob import BlobClient, BlobServiceClient

app = func.FunctionApp()

_credential = ManagedIdentityCredential(client_id=os.environ["AZURE_CLIENT_ID"])
UPLOADS = BlobServiceClient(os.environ["UPLOADS_BLOB_URL"], credential=_credential)
FILES = BlobServiceClient(os.environ["FILES_BLOB_URL"], credential=_credential)
TABLE = TableClient(os.environ["FILES_TABLE_URL"], os.environ["FILES_TABLE"], credential=_credential)
OCR = DocumentIntelligenceClient(os.environ["DOCINTEL_ENDPOINT"], _credential)

MAX_BYTES = int(os.environ["MAX_UPLOAD_MB"]) * 1024 * 1024
MAX_TEXT = 30_000  # Table Storage string properties hold up to 64 KiB (32 K UTF-16 characters)
MAX_ATTEMPTS = 5  # keep in sync with maxDequeueCount in host.json
FINAL = {"done", "rejected"}
BLOB_PATH = re.compile(r"^/incoming/([A-Za-z0-9_-]{1,64})/([0-9a-f]{32})$")
MAGIC = {
    "application/pdf": (b"%PDF",),
    "image/png": (b"\x89PNG\r\n\x1a\n",),
    "image/jpeg": (b"\xff\xd8\xff",),
    "image/tiff": (b"II*\x00", b"MM\x00*"),
}


def _now() -> str:
    return datetime.now(timezone.utc).isoformat()


def _claim(tenant: str, file_id: str, etag: str) -> dict | None:
    """Mark the record `processing`; None when there is nothing to do (unknown, already final, or taken)."""
    try:
        entity = TABLE.get_entity(partition_key=tenant, row_key=file_id)
    except ResourceNotFoundError:
        logging.warning("no record for %s/%s: not issued by the API, ignoring", tenant, file_id)
        return None
    if entity.get("status") in FINAL and entity.get("etag") == etag:
        logging.info("duplicate verdict for %s, already %s", file_id, entity["status"])
        return None
    entity.update(status="processing", etag=etag, updated_at=_now())
    try:
        TABLE.update_entity(entity, mode=UpdateMode.MERGE, etag=entity.metadata["etag"],
                            match_condition=MatchConditions.IfNotModified)
    except ResourceModifiedError:
        logging.info("record %s changed concurrently, leaving it to the other attempt", file_id)
        return None
    return entity


def _finish(entity: dict, status: str, **fields: object) -> None:
    update = {"PartitionKey": entity["PartitionKey"], "RowKey": entity["RowKey"],
              "status": status, "updated_at": _now(), **fields}
    TABLE.update_entity(update, mode=UpdateMode.MERGE)


def _move(source: BlobClient, target: BlobClient) -> None:
    """Server-side copy (Put Blob From URL, source authorised with our token), then delete the source.
    A missing source means an earlier attempt already moved it: only this function deletes from incoming."""
    token = _credential.get_token("https://storage.azure.com/.default").token
    try:
        target.upload_blob_from_url(source.url, overwrite=True, source_authorization=f"Bearer {token}")
        source.delete_blob()
    except ResourceNotFoundError:
        logging.info("%s already moved", source.blob_name)


def _extract(content: bytes) -> tuple[str, int]:
    poller = OCR.begin_analyze_document("prebuilt-read", io.BytesIO(content),
                                        content_type="application/octet-stream")
    result = poller.result()
    try:  # the service keeps results for 24 h; we have ours, delete it now
        OCR.delete_analyze_result("prebuilt-read", poller.details["operation_id"])
    except Exception:  # noqa: BLE001 - best effort, the service expires it anyway
        logging.warning("could not delete the analyze result", exc_info=True)
    return result.content or "", len(result.pages or [])


def _process(event: dict) -> None:
    data = event["data"]
    match = BLOB_PATH.match(unquote(urlparse(data["blobUri"]).path))
    if not match:
        logging.warning("ignoring verdict for %s", data.get("blobUri"))
        return
    tenant, file_id = match.groups()
    entity = _claim(tenant, file_id, data["eTag"])
    if entity is None:
        return

    key = f"{tenant}/{file_id}"
    verdict = data["scanResultType"]
    details = data.get("scanResultDetails") or {}
    incoming = UPLOADS.get_blob_client("incoming", key)

    if verdict == "Malicious":
        threat = ", ".join(details.get("malwareNamesFound") or ["unknown"])
        logging.warning("malware verdict for %s: %s", key, threat)
        _move(incoming, FILES.get_blob_client("quarantine", key))
        _finish(entity, "rejected", threat=threat)
        return
    if verdict != "No threats found":
        # "Not Scanned", "Error", timeouts…: never treat a missing verdict as clean.
        _finish(entity, "review", threat=details.get("notScannedReason") or verdict)
        return

    clean = FILES.get_blob_client("clean", key)
    try:
        props = incoming.get_blob_properties()
        source = incoming
    except ResourceNotFoundError:  # moved by an earlier attempt
        props = clean.get_blob_properties()
        source = clean
    if props.size > MAX_BYTES:  # a SAS cannot cap size; enforce it here
        _finish(entity, "review", threat=f"too large: {props.size} bytes")
        return
    content = source.download_blob().readall()
    if not content.startswith(MAGIC.get(entity["content_type"], ())):
        _finish(entity, "review", threat="content does not match the declared type")
        return

    _move(incoming, clean)
    text, pages = _extract(content)
    _finish(entity, "done", pages=pages, text=text[:MAX_TEXT], truncated=len(text) > MAX_TEXT)
    logging.info("processed %s: %d pages", key, pages)


@app.queue_trigger(arg_name="msg", queue_name="%SCAN_RESULTS_QUEUE%", connection="ScanResults")
def scan_result(msg: func.QueueMessage) -> None:
    body = json.loads(msg.get_body())
    events = body if isinstance(body, list) else [body]
    for event in events:
        try:
            _process(event)
        except Exception:
            if msg.dequeue_count < MAX_ATTEMPTS:
                raise  # the queue redelivers it after the visibility timeout
            logging.exception("giving up on %s", event.get("subject"))
            match = BLOB_PATH.match(unquote(urlparse(event["data"]["blobUri"]).path))
            if match:
                _finish({"PartitionKey": match[1], "RowKey": match[2]}, "failed")
