"""Producer: records a job as pending, enqueues it and answers 202 (Lambda function URL, payload 2.0)."""

import json
import os
import time
import uuid

import boto3

TABLE = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])
SQS = boto3.client("sqs")
QUEUE_URL = os.environ["QUEUE_URL"]
STATUS_TTL_DAYS = int(os.environ.get("STATUS_TTL_DAYS", "30"))
JOB_TYPES = {"report", "nightly-report"}


def _response(status: int, body: object) -> dict:
    return {"statusCode": status, "headers": {"content-type": "application/json"}, "body": json.dumps(body, default=str)}


def _create(event: dict) -> dict:
    try:
        payload = json.loads(event.get("body") or "{}")
    except json.JSONDecodeError:
        return _response(400, {"error": "body must be JSON"})
    job_type, params = payload.get("type"), payload.get("params", {})
    if job_type not in JOB_TYPES or not isinstance(params, dict):
        return _response(400, {"error": f"type must be one of {sorted(JOB_TYPES)}, params an object"})

    now = int(time.time())
    job_id = str(uuid.uuid4())  # also the idempotency key the worker uses
    TABLE.put_item(
        Item={"job_id": job_id, "type": job_type, "status": "pending", "attempts": 0,
              "created_at": now, "updated_at": now, "expires_at": now + STATUS_TTL_DAYS * 86400},
        ConditionExpression="attribute_not_exists(job_id)",
    )
    # The message carries references, never the data itself (SQS caps a message at 1 MiB).
    SQS.send_message(QueueUrl=QUEUE_URL, MessageBody=json.dumps({"job_id": job_id, "type": job_type, "params": params}))
    return _response(202, {"job_id": job_id, "status_url": f"/jobs/{job_id}"})


def handler(event: dict, _context: object) -> dict:
    method = event["requestContext"]["http"]["method"]
    path = event.get("rawPath", "/")

    if method == "POST" and path == "/jobs":
        return _create(event)
    if method == "GET" and path.startswith("/jobs/"):
        item = TABLE.get_item(Key={"job_id": path.removeprefix("/jobs/")}).get("Item")
        return _response(200, item) if item else _response(404, {"error": "not found"})
    return _response(404, {"error": "route not found"})
