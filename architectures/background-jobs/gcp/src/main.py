"""Background jobs on Cloud Run functions: a producer (`api`) and a Pub/Sub push worker (`worker`).

Message: {"job_id": str, "type": str, "params": {...}}. The job id is the idempotency key: the API
uses a UUID, scheduled jobs get "<type>:<YYYY-MM-DD>" from the publish date.
"""

import base64
import datetime as dt
import json
import os
import uuid

import functions_framework
from google.api_core.exceptions import PreconditionFailed
from google.cloud import firestore, pubsub_v1, storage

DB = firestore.Client(database=os.environ["FIRESTORE_DATABASE"])
JOBS = DB.collection("jobs")
RETENTION = dt.timedelta(days=int(os.environ.get("RETENTION_DAYS", "30")))
JOB_TYPES = {"report", "nightly-report"}

# Created lazily: each function only builds the client it uses.
_publisher = None
_bucket = None


def _now() -> dt.datetime:
    return dt.datetime.now(dt.timezone.utc)


def _json(status: int, body: object):
    return json.dumps(body, default=str), status, {"content-type": "application/json"}


@functions_framework.http
def api(request):
    global _publisher
    path = request.path.rstrip("/")

    # /healthz is reserved by Cloud Run's front end on *.run.app URLs; /health is the one that reaches us.
    if request.method == "GET" and path in ("/health", "/healthz"):
        return "", 204

    if request.method == "POST" and path == "/jobs":
        payload = request.get_json(silent=True) or {}
        job_type, params = payload.get("type"), payload.get("params", {})
        if job_type not in JOB_TYPES or not isinstance(params, dict):
            return _json(400, {"error": f"type must be one of {sorted(JOB_TYPES)}, params an object"})

        job_id, now = str(uuid.uuid4()), _now()
        JOBS.document(job_id).create({
            "job_id": job_id, "type": job_type, "status": "pending", "attempts": 0,
            "created_at": now, "updated_at": now, "expire_at": now + RETENTION,
        })
        _publisher = _publisher or pubsub_v1.PublisherClient()
        message = {"job_id": job_id, "type": job_type, "params": params}
        try:
            _publisher.publish(os.environ["JOBS_TOPIC"], json.dumps(message).encode()).result(timeout=10)
        except Exception as exc:  # noqa: BLE001 - report any enqueue failure to the caller
            JOBS.document(job_id).update({"status": "failed", "error": f"enqueue failed: {exc}", "updated_at": _now()})
            return _json(503, {"error": "could not enqueue the job", "job_id": job_id})
        return _json(202, {"job_id": job_id, "status_url": f"/jobs/{job_id}"})

    if request.method == "GET" and path.startswith("/jobs/"):
        snap = JOBS.document(path.removeprefix("/jobs/")).get()
        if not snap.exists:
            return _json(404, {"error": "not found"})
        job = snap.to_dict()
        job.pop("expire_at", None)
        return _json(200, job)

    return _json(404, {"error": "route not found"})


def run_job(job_type: str, params: dict) -> dict:
    """The actual work. Replace with yours; keep it idempotent."""
    return {"type": job_type, "params": params, "generated_at": _now().isoformat()}


@functions_framework.http
def worker(request):
    """Pub/Sub push endpoint: any 2xx acks the message, anything else is retried and then dead-lettered."""
    global _bucket
    envelope = request.get_json(silent=True) or {}
    message = envelope.get("message") or {}
    try:
        job = json.loads(base64.b64decode(message.get("data", "")) or b"{}")
    except ValueError:
        print(json.dumps({"severity": "ERROR", "message": "message is not JSON", "id": message.get("messageId")}))
        return "message is not JSON", 400

    job_type = job.get("type")
    job_id = job.get("job_id") or f"{job_type}:{message.get('publishTime', '')[:10]}"
    ref, now = JOBS.document(job_id), _now()

    snap = ref.get()
    if snap.exists and snap.get("status") == "succeeded":
        return "", 204  # a redelivery of a job that already finished: nothing to do

    record = {"job_id": job_id, "type": job_type, "status": "running", "updated_at": now,
              "attempts": int(envelope.get("deliveryAttempt") or 1)}
    if not snap.exists:  # scheduled jobs have no pending record
        record |= {"created_at": now, "expire_at": now + RETENTION}
    ref.set(record, merge=True)

    if job_type not in JOB_TYPES:
        ref.update({"status": "failed", "error": f"unknown job type {job_type!r}", "updated_at": _now()})
        return "unknown job type", 422  # retried with back-off, then dead-lettered

    result = run_job(job_type, job.get("params") or {})

    _bucket = _bucket or storage.Client().bucket(os.environ["RESULTS_BUCKET"])
    blob = _bucket.blob(f"results/{job_id}.json")
    try:
        # Create-only: the worker may not overwrite, and an earlier attempt may already have written it.
        blob.upload_from_string(json.dumps(result), content_type="application/json", if_generation_match=0)
    except PreconditionFailed:
        pass

    ref.update({"status": "succeeded", "result": blob.name, "error": None, "updated_at": _now()})
    return "", 204
