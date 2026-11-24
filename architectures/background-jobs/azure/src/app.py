"""Background jobs on Azure: one image, three roles.

    python app.py serve              API: POST /jobs, GET /jobs/{id}, GET /healthz (Container App)
    python app.py work               worker: drain up to WORKER_MAX_MESSAGES jobs and exit (event-driven job)
    python app.py enqueue <type>     scheduler: enqueue "<type>:<UTC date>" (scheduled job)

Every client authenticates with the container's managed identity (AZURE_CLIENT_ID); there are no keys.
"""

import json
import os
import re
import sys
import uuid
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from azure.core.exceptions import ResourceNotFoundError
from azure.data.tables import TableClient, UpdateMode
from azure.identity import DefaultAzureCredential
from azure.servicebus import AutoLockRenewer, ServiceBusClient, ServiceBusMessage
from azure.storage.blob import BlobServiceClient

CREDENTIAL = DefaultAzureCredential()
QUEUE = os.environ["QUEUE_NAME"]
KNOWN_TYPES = {"report", "nightly-report"}
JOB_TYPE = re.compile(r"^[a-z][a-z0-9-]{0,40}$")


def now() -> str:
    return datetime.now(timezone.utc).isoformat()


def bus() -> ServiceBusClient:
    return ServiceBusClient(os.environ["SERVICEBUS_NAMESPACE"], CREDENTIAL)


def status_table() -> TableClient:
    return TableClient(os.environ["TABLE_ENDPOINT"], os.environ["TABLE_NAME"], credential=CREDENTIAL)


def send(job_id: str, job_type: str, params: dict) -> None:
    body = json.dumps({"job_id": job_id, "type": job_type, "params": params})
    # MessageId = job_id: the queue's duplicate detection drops a second send of the same job.
    with bus() as client, client.get_queue_sender(QUEUE) as sender:
        sender.send_messages(ServiceBusMessage(body, message_id=job_id, content_type="application/json"))


def save(table: TableClient, job_id: str, **fields) -> None:
    table.upsert_entity({"PartitionKey": job_id, "RowKey": "job", "updated_at": now(), **fields}, mode=UpdateMode.MERGE)


def get(table: TableClient, job_id: str) -> dict | None:
    try:
        entity = table.get_entity(job_id, "job")
    except ResourceNotFoundError:
        return None
    return {"job_id": job_id, **{k: v for k, v in entity.items() if k not in ("PartitionKey", "RowKey")}}


# --- API --------------------------------------------------------------------------------------------
class Api(BaseHTTPRequestHandler):
    def reply(self, status: int, body: object) -> None:
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self) -> None:
        if self.path == "/healthz":
            return self.reply(200, {"ok": True})
        if self.path.startswith("/jobs/"):
            job = get(status_table(), self.path.removeprefix("/jobs/"))
            return self.reply(200, job) if job else self.reply(404, {"error": "not found"})
        self.reply(404, {"error": "route not found"})

    def do_POST(self) -> None:
        if self.path != "/jobs":
            return self.reply(404, {"error": "route not found"})
        try:
            payload = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
        except json.JSONDecodeError:
            return self.reply(400, {"error": "body must be JSON"})
        job_type, params = payload.get("type"), payload.get("params", {})
        if not isinstance(job_type, str) or not JOB_TYPE.match(job_type) or not isinstance(params, dict):
            return self.reply(400, {"error": "type (lowercase name) is required; params must be an object"})

        job_id = str(uuid.uuid4())
        save(status_table(), job_id, type=job_type, status="pending", attempts=0, created_at=now())
        send(job_id, job_type, params)
        self.reply(202, {"job_id": job_id, "status_url": f"/jobs/{job_id}"})


# --- worker -----------------------------------------------------------------------------------------
def run_job(job: dict) -> dict:
    """The actual work. Unknown types raise, so the message is retried and finally dead-lettered."""
    if job["type"] not in KNOWN_TYPES:
        raise ValueError(f"unknown job type {job['type']!r}")
    return {"job_id": job["job_id"], "type": job["type"], "params": job["params"], "finished_at": now()}


def work() -> None:
    table = status_table()
    results = BlobServiceClient(os.environ["BLOB_ENDPOINT"], credential=CREDENTIAL).get_container_client(
        os.environ["RESULTS_CONTAINER"]
    )
    max_deliveries = int(os.environ.get("MAX_DELIVERY_COUNT", "5"))

    with bus() as client, client.get_queue_receiver(QUEUE) as receiver, AutoLockRenewer() as renewer:
        messages = receiver.receive_messages(max_message_count=int(os.environ.get("WORKER_MAX_MESSAGES", "1")), max_wait_time=10)
        for message in messages:
            renewer.register(receiver, message, max_lock_renewal_duration=3600)  # long jobs keep their lock
            job = json.loads(str(message))
            job_id = job["job_id"]

            if (get(table, job_id) or {}).get("status") == "succeeded":  # already done: redelivery
                receiver.complete_message(message)
                continue

            save(table, job_id, type=job["type"], status="running", attempts=message.delivery_count)
            try:
                result = run_job(job)
            except Exception as exc:  # leave the message locked: it comes back after the lock expires
                last = message.delivery_count >= max_deliveries
                save(table, job_id, status="failed" if last else "pending", error=str(exc))
                print(json.dumps({"job_id": job_id, "error": str(exc), "delivery": message.delivery_count}), flush=True)
                continue

            name = f"{job_id}.json"
            results.upload_blob(name, json.dumps(result), overwrite=True)
            save(table, job_id, status="succeeded", result=f"{results.container_name}/{name}", error="")
            receiver.complete_message(message)  # only after the result and the status are stored
            print(json.dumps({"job_id": job_id, "status": "succeeded"}), flush=True)


# --- scheduler --------------------------------------------------------------------------------------
def enqueue(job_type: str) -> None:
    # One job per period: the date is part of the id, so a retried run cannot enqueue it twice.
    job_id = f"{job_type}:{datetime.now(timezone.utc):%Y-%m-%d}"
    send(job_id, job_type, {})
    print(json.dumps({"job_id": job_id, "status": "enqueued"}), flush=True)


if __name__ == "__main__":
    command = sys.argv[1] if len(sys.argv) > 1 else "serve"
    if command == "serve":
        ThreadingHTTPServer(("0.0.0.0", 8080), Api).serve_forever()
    elif command == "work":
        work()
    elif command == "enqueue" and len(sys.argv) == 3:
        enqueue(sys.argv[2])
    else:
        sys.exit(__doc__)
