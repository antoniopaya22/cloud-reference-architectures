"""File processor on Cloud Run functions, triggered by Eventarc.

It only receives events from two buckets the malware scanner writes to, so it never touches an unscanned
upload:
- clean:      download the file, check its real type, OCR it with Document AI, store text and status;
- quarantine: mark the file "rejected" (the object itself is never read).
Events arrive at least once: a Firestore transaction claims the record per object generation, so a
duplicate is skipped and a retry after a crash simply runs again.
"""

import datetime as dt
import json
import os

import functions_framework
from google.api_core import exceptions as gexc
from google.api_core.client_options import ClientOptions
from google.cloud import documentai, firestore, storage

DB = firestore.Client(database=os.environ["FIRESTORE_DATABASE"])
FILES = DB.collection("files")
STORAGE = storage.Client()
OCR = documentai.DocumentProcessorServiceClient(
    client_options=ClientOptions(api_endpoint=f"{os.environ['DOCUMENTAI_LOCATION']}-documentai.googleapis.com")
)
PROCESSOR = os.environ["DOCUMENTAI_PROCESSOR"]
CLEAN_BUCKET = os.environ["CLEAN_BUCKET"]
QUARANTINE_BUCKET = os.environ["QUARANTINE_BUCKET"]
MAX_BYTES = int(os.environ["MAX_UPLOAD_BYTES"])
MAX_TEXT = int(os.environ.get("MAX_TEXT_CHARS", "30000"))
FINAL = {"done", "rejected", "review", "failed"}
MAGIC = {
    "application/pdf": (b"%PDF",),
    "image/png": (b"\x89PNG\r\n\x1a\n",),
    "image/jpeg": (b"\xff\xd8\xff",),
    "image/tiff": (b"II*\x00", b"MM\x00*"),
}


def _log(severity: str, message: str, **fields: object) -> None:
    print(json.dumps({"severity": severity, "message": message, **fields}), flush=True)


def _now() -> dt.datetime:
    return dt.datetime.now(dt.timezone.utc)


@firestore.transactional
def _claim(tx, ref, generation: str, status: str):
    """Move the record to `status` unless this generation already reached a final state."""
    snap = ref.get(transaction=tx)
    if not snap.exists:
        return None
    record = snap.to_dict()
    if record.get("generation") == generation and record.get("status") in FINAL:
        return None
    tx.update(ref, {"status": status, "generation": generation, "updated_at": _now(),
                    "expires_at": firestore.DELETE_FIELD})
    return record


def _finish(ref, status: str, **fields: object) -> None:
    ref.update({"status": status, "updated_at": _now(), **fields})
    _log("INFO", "file finished", file_id=ref.id, status=status)


@functions_framework.cloud_event
def handle(event):
    data = event.data
    bucket, name, generation = data["bucket"], data["name"], str(data["generation"])
    ref = FILES.document(name.rsplit("/", 1)[-1])

    if bucket == QUARANTINE_BUCKET:
        if _claim(DB.transaction(), ref, generation, "rejected") is not None:
            _finish(ref, "rejected", threat="malware or blocked content (see scanner logs)")
        return
    if bucket != CLEAN_BUCKET:
        _log("ERROR", "event from an unexpected bucket", bucket=bucket)
        return

    record = _claim(DB.transaction(), ref, generation, "processing")
    if record is None:
        _log("INFO", "duplicate or unknown file, skipped", key=name, generation=generation)
        return

    if int(data.get("size", 0)) > MAX_BYTES:
        return _finish(ref, "review", threat=None, text=None, reason="file too large")

    content = STORAGE.bucket(bucket).blob(name).download_as_bytes(if_generation_match=int(generation))
    declared = record.get("content_type")
    if not content.startswith(MAGIC.get(declared, (b"\x00invalid",))):
        return _finish(ref, "review", reason="content does not match the declared type")

    try:
        result = OCR.process_document(
            request=documentai.ProcessRequest(
                name=PROCESSOR,
                raw_document=documentai.RawDocument(content=content, mime_type=declared),
                imageless_mode=True,  # up to 30 pages per online request instead of 15
            )
        )
    except gexc.InvalidArgument as err:  # unsupported or too many pages: a person has to look at it
        _log("WARNING", "document rejected by OCR", file_id=ref.id, error=str(err))
        return _finish(ref, "review", reason="document not accepted by OCR")
    # Any other error propagates: Eventarc retries and the claim lets the retry run.

    text = result.document.text or ""
    _finish(ref, "done", pages=len(result.document.pages), text=text[:MAX_TEXT], truncated=len(text) > MAX_TEXT)
