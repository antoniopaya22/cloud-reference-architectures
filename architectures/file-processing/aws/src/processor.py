"""Processor: starts from GuardDuty's verdict, never from the upload.

One SQS queue feeds two kinds of messages:
- GuardDuty Malware Protection Object Scan Result (via EventBridge): reject, send to review, or extract text.
- Textract job completion (via SNS) for PDFs and TIFFs, which may have many pages.

Delivery is at least once: the claim is a conditional write keyed on the object's ETag, and every
final write is idempotent, so duplicates and retries are harmless.
"""

import hashlib
import json
import logging
import os
import time

import boto3
from botocore.exceptions import ClientError

BUCKET = os.environ["BUCKET_NAME"]
TOPIC_ARN = os.environ["TEXTRACT_TOPIC_ARN"]
TEXTRACT_ROLE_ARN = os.environ["TEXTRACT_ROLE_ARN"]
MAX_TEXT_CHARS = int(os.environ.get("MAX_TEXT_CHARS", "30000"))
SCAN_RESULT = "GuardDuty Malware Protection Object Scan Result"
ASYNC_TYPES = {"application/pdf", "image/tiff"}  # possibly multi-page: never wait inside the function
SYNC_MAX_BYTES = 10 * 1024 * 1024  # DetectDocumentText limit; bigger images go asynchronous too
MAGIC = {
    "application/pdf": (b"%PDF",),
    "image/png": (b"\x89PNG\r\n\x1a\n",),
    "image/jpeg": (b"\xff\xd8\xff",),
    "image/tiff": (b"II*\x00", b"MM\x00*"),
}

S3 = boto3.client("s3")
TEXTRACT = boto3.client("textract")
TABLE = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])
log = logging.getLogger()
log.setLevel(logging.INFO)


def _set(file_id: str, status: str, **fields: object) -> None:
    """Final, idempotent status write. Records that do not exist (expired, foreign keys) are left alone."""
    values = {"status": status, "updated_at": int(time.time()), **fields}
    names = {f"#{k}": k for k in values}
    try:
        TABLE.update_item(
            Key={"file_id": file_id},
            UpdateExpression="SET " + ", ".join(f"#{k} = :{k}" for k in values) + " REMOVE expires_at",
            ConditionExpression="attribute_exists(file_id)",
            ExpressionAttributeNames=names,
            ExpressionAttributeValues={f":{k}": v for k, v in values.items()},
        )
    except ClientError as err:
        if err.response["Error"]["Code"] != "ConditionalCheckFailedException":
            raise
        log.warning("no record for file %s", file_id)


def _claim(file_id: str, etag: str) -> dict | None:
    """Moves the record to `processing` unless this exact object was already finished."""
    try:
        return TABLE.update_item(
            Key={"file_id": file_id},
            UpdateExpression="SET #s = :processing, etag = :etag, updated_at = :now REMOVE expires_at",
            ConditionExpression="attribute_exists(file_id) AND NOT (etag = :etag AND #s IN (:done, :rejected))",
            ExpressionAttributeNames={"#s": "status"},
            ExpressionAttributeValues={
                ":processing": "processing",
                ":etag": etag,
                ":now": int(time.time()),
                ":done": "done",
                ":rejected": "rejected",
            },
            ReturnValues="ALL_NEW",
        )["Attributes"]
    except ClientError as err:
        if err.response["Error"]["Code"] == "ConditionalCheckFailedException":
            return None
        raise


def _store_text(file_id: str, lines: list[str], pages: int) -> None:
    text = "\n".join(lines)
    _set(file_id, "done", text=text[:MAX_TEXT_CHARS], truncated=len(text) > MAX_TEXT_CHARS, pages=pages)


def on_scan_result(detail: dict) -> None:
    obj = detail["s3ObjectDetails"]
    if obj["bucketName"] != BUCKET:
        return
    key, etag, version = obj["objectKey"], obj["eTag"], obj.get("versionId")
    file_id = key.rsplit("/", 1)[-1]
    result = detail["scanResultDetails"]["scanResultStatus"]

    if result == "THREATS_FOUND":
        threat = (detail["scanResultDetails"].get("threats") or [{}])[0].get("name", "unknown")
        log.warning("malware found", extra={"file_id": file_id, "threat": threat})
        _set(file_id, "rejected", threat=threat)  # the object stays unreadable (bucket policy) until it expires
        return
    if result != "NO_THREATS_FOUND":  # UNSUPPORTED, ACCESS_DENIED, FAILED: never treat "no verdict" as clean
        _set(file_id, "review", reason=f"scan:{result}")
        return

    record = _claim(file_id, etag)
    if record is None:
        log.info("duplicate scan result ignored", extra={"file_id": file_id})
        return

    s3_object = {"Bucket": BUCKET, "Name": key} | ({"Version": version} if version else {})
    # Real type from the first bytes. Raises AccessDenied (and the message is retried) if GuardDuty
    # has not written the clean tag yet: the bucket policy only lets tagged-clean objects be read.
    version_arg = {"VersionId": version} if version else {}
    first_bytes = S3.get_object(Bucket=BUCKET, Key=key, Range="bytes=0-7", **version_arg)
    head = first_bytes["Body"].read()
    size = int(first_bytes["ContentRange"].rsplit("/", 1)[-1])
    content_type = record["content_type"]
    if not head.startswith(MAGIC[content_type]):
        _set(file_id, "review", reason="content does not match declared type")
        return

    if content_type in ASYNC_TYPES or size > SYNC_MAX_BYTES:
        TEXTRACT.start_document_text_detection(
            DocumentLocation={"S3Object": s3_object},
            ClientRequestToken=hashlib.sha256(f"{key}:{version or etag}".encode()).hexdigest()[:64],
            JobTag=file_id,
            NotificationChannel={"SNSTopicArn": TOPIC_ARN, "RoleArn": TEXTRACT_ROLE_ARN},
        )
        return  # the completion message arrives on the same queue

    page = TEXTRACT.detect_document_text(Document={"S3Object": s3_object})
    lines = [b["Text"] for b in page["Blocks"] if b["BlockType"] == "LINE"]
    _store_text(file_id, lines, page["DocumentMetadata"]["Pages"])


def on_textract_done(message: dict) -> None:
    file_id = message["JobTag"]
    if message["Status"] != "SUCCEEDED":
        _set(file_id, "failed", reason=f"textract:{message['Status']}")
        return
    lines, pages, token = [], 0, None
    while True:
        page = TEXTRACT.get_document_text_detection(JobId=message["JobId"], **({"NextToken": token} if token else {}))
        pages = page["DocumentMetadata"]["Pages"]
        lines += [b["Text"] for b in page["Blocks"] if b["BlockType"] == "LINE"]
        token = page.get("NextToken")
        if not token:
            break
    _store_text(file_id, lines, pages)


def handler(event: dict, _context: object) -> dict:
    failures = []
    for record in event["Records"]:
        try:
            body = json.loads(record["body"])
            if body.get("detail-type") == SCAN_RESULT:
                on_scan_result(body["detail"])
            elif "JobId" in body:
                on_textract_done(body)
            else:
                log.warning("unknown message ignored", extra={"message_id": record["messageId"]})
        except Exception:
            log.exception("message failed, will be retried", extra={"message_id": record["messageId"]})
            failures.append({"itemIdentifier": record["messageId"]})
    return {"batchItemFailures": failures}  # only failed messages go back to the queue
