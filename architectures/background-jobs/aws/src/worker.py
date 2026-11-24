"""Worker: SQS event source mapping with partial batch responses. Idempotent per job_id."""

import json
import os
import time

import boto3
from botocore.exceptions import ClientError

TABLE = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])
S3 = boto3.client("s3")
BUCKET = os.environ["RESULTS_BUCKET"]
STATUS_TTL_DAYS = int(os.environ.get("STATUS_TTL_DAYS", "30"))


def report(job: dict) -> dict:
    """The actual work. Replace with yours; keep it safe to run twice for the same job_id."""
    return {"job_id": job["job_id"], "type": job["type"], "params": job.get("params", {}), "generated_at": int(time.time())}


HANDLERS = {"report": report, "nightly-report": report}


def _start(job: dict) -> bool:
    """Marks the job running (creating the record for scheduled jobs). False if it already succeeded."""
    now = int(time.time())
    try:
        TABLE.update_item(
            Key={"job_id": job["job_id"]},
            UpdateExpression="SET #s = :running, #t = :type, updated_at = :now, expires_at = :exp, "
                             "created_at = if_not_exists(created_at, :now) ADD attempts :one",
            ConditionExpression="attribute_not_exists(job_id) OR #s <> :done",
            ExpressionAttributeNames={"#s": "status", "#t": "type"},
            ExpressionAttributeValues={":running": "running", ":done": "succeeded", ":type": job["type"],
                                       ":now": now, ":exp": now + STATUS_TTL_DAYS * 86400, ":one": 1},
        )
        return True
    except ClientError as err:
        if err.response["Error"]["Code"] == "ConditionalCheckFailedException":
            return False  # duplicate delivery of a finished job: nothing to do
        raise


def _process(job: dict) -> None:
    if not _start(job):
        return
    key = f"results/{job['job_id']}.json"
    try:
        handler = HANDLERS.get(job["type"])
        if handler is None:
            raise ValueError(f"unknown job type {job['type']!r}")  # retried, then dead-lettered
        S3.put_object(Bucket=BUCKET, Key=key, Body=json.dumps(handler(job)).encode(), ContentType="application/json")
    except Exception as exc:
        _set(job["job_id"], "failed", "error", str(exc)[:500])  # "running" again on the next delivery
        raise
    _set(job["job_id"], "succeeded", "result", key)


def _set(job_id: str, status: str, attribute: str, value: str) -> None:
    TABLE.update_item(
        Key={"job_id": job_id},
        UpdateExpression="SET #s = :status, #a = :value, updated_at = :now",
        ExpressionAttributeNames={"#s": "status", "#a": attribute},
        ExpressionAttributeValues={":status": status, ":value": value, ":now": int(time.time())},
    )


def handler(event: dict, _context: object) -> dict:
    failures = []
    for record in event["Records"]:
        try:
            _process(json.loads(record["body"]))
        except Exception as exc:  # noqa: BLE001 - report the message, keep the rest of the batch
            print(json.dumps({"level": "error", "messageId": record["messageId"], "error": str(exc)}))
            failures.append({"itemIdentifier": record["messageId"]})
    # Only these messages become visible again; the rest of the batch is deleted.
    return {"batchItemFailures": failures}
