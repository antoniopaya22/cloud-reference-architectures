"""Background jobs on one host: API (producer), worker (consumer) and the scheduler's enqueue command.

    python app.py serve                 # POST /jobs, GET /jobs/<id>, GET /jobs/<id>/result, GET /healthz
    python app.py work                  # consume the "jobs" queue, one message at a time
    python app.py enqueue <type>        # periodic job: job_id "<type>:<UTC date>" is its idempotency key

Message: {"job_id": str, "type": str, "params": {...}}. Delivery is at least once; the jobs table
(job_id primary key) and the "succeeded" check make a repeated message harmless.
"""

import datetime as dt
import json
import logging
import os
import pathlib
import re
import signal
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pika
import psycopg

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
logging.getLogger("pika").setLevel(logging.WARNING)
log = logging.getLogger("jobs")

EXCHANGE = os.environ.get("JOBS_EXCHANGE", "jobs")
QUEUE = os.environ.get("JOBS_QUEUE", "jobs")
RESULTS = pathlib.Path(os.environ.get("RESULTS_DIR", "/results"))
KNOWN_TYPES = {"report", "nightly-report"}
JOB_ID = re.compile(r"^[A-Za-z0-9:._-]{1,128}$")
HEARTBEAT_FILE = pathlib.Path("/tmp/worker-alive")


def _secret(name: str) -> str:
    return pathlib.Path(os.environ[f"{name}_FILE"]).read_text().strip()


def _db() -> psycopg.Connection:
    return psycopg.connect(
        host=os.environ["DB_HOST"], dbname=os.environ["DB_NAME"],
        user=os.environ["DB_USER"], password=_secret("DB_PASSWORD"), autocommit=True,
    )


def _broker(attempts: int = 5) -> pika.Connection:
    # pika's thread-safe Connection runs the socket I/O (and heartbeats) on its own thread,
    # so a long job or a slow request never gets the connection dropped by the broker.
    credentials = pika.PlainCredentials(os.environ["AMQP_USER"], _secret("AMQP_PASSWORD"))
    params = pika.ConnectionParameters(
        host=os.environ["AMQP_HOST"], virtual_host=os.environ.get("AMQP_VHOST", "jobs"),
        credentials=credentials, heartbeat=30, connection_attempts=attempts, retry_delay=2,
    )
    return pika.Connection(params)


class Publisher:
    """One connection per process; each publish waits for the broker's confirm.

    Publishes are serialised by a lock, so there is at most one unconfirmed message and no delivery-tag
    bookkeeping: a Basic.Return (unroutable) arrives before its Basic.Ack, a Basic.Nack means the broker
    refused it (for example the queue is full: overflow = reject-publish).
    """

    def __init__(self, connect_attempts: int = 5) -> None:
        self._attempts = connect_attempts
        self._lock = threading.Lock()
        self._conn: pika.Connection | None = None
        self._channel = None
        self._confirmed = threading.Event()
        self._outcome = ""

    def _on_return(self, _ch, _method, _props, _body) -> None:
        self._outcome = "unroutable"

    def _on_confirm(self, frame) -> None:
        if not self._outcome:
            self._outcome = "ack" if isinstance(frame.method, pika.spec.Basic.Ack) else "nack"
        self._confirmed.set()

    def _open(self) -> None:
        self.close_unlocked()
        self._conn = _broker(self._attempts)
        self._channel = self._conn.channel()
        self._channel.add_on_return_callback(self._on_return)
        self._channel.confirm_delivery(self._on_confirm)

    def publish(self, message: dict) -> None:
        body = json.dumps(message).encode()
        props = pika.BasicProperties(
            content_type="application/json", delivery_mode=pika.DeliveryMode.Persistent,
            message_id=message["job_id"],
        )
        with self._lock:
            for attempt in (1, 2):
                try:
                    if self._channel is None or not self._channel.is_open:
                        self._open()
                    self._outcome = ""
                    self._confirmed.clear()
                    self._channel.basic_publish(EXCHANGE, QUEUE, body, props, mandatory=True)
                    if not self._confirmed.wait(10):
                        raise TimeoutError("no publisher confirm within 10 s")
                    break
                except Exception:
                    self.close_unlocked()
                    if attempt == 2:
                        raise
            if self._outcome != "ack":
                raise RuntimeError(f"broker did not accept the message: {self._outcome}")

    def close_unlocked(self) -> None:
        if self._conn is not None and self._conn.is_open:
            self._conn.close()
        self._conn = self._channel = None


# --- API --------------------------------------------------------------------------------------------

PUBLISHER = Publisher(connect_attempts=1)  # an HTTP caller should get a quick 503, not wait for retries


class Api(BaseHTTPRequestHandler):
    def _send(self, status: int, body: object, content_type: str = "application/json") -> None:
        data = body if isinstance(body, bytes) else json.dumps(body, default=str).encode()
        self.send_response(status)
        self.send_header("content-type", content_type)
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, fmt: str, *args: object) -> None:
        log.info("%s %s", self.address_string(), fmt % args)

    def do_GET(self) -> None:  # noqa: N802
        parts = [p for p in self.path.split("/") if p]
        if parts == ["healthz"]:
            with _db() as conn:
                conn.execute("SELECT 1")
            return self._send(200, {"status": "ok"})
        if len(parts) in (2, 3) and parts[0] == "jobs" and JOB_ID.match(parts[1]):
            with _db() as conn:
                row = conn.execute(
                    "SELECT job_id, type, status, attempts, result, error, created_at, updated_at "
                    "FROM jobs WHERE job_id = %s", (parts[1],),
                ).fetchone()
            if row is None:
                return self._send(404, {"error": "job not found"})
            job = dict(zip(("job_id", "type", "status", "attempts", "result", "error", "created_at", "updated_at"), row))
            if len(parts) == 2:
                return self._send(200, job)
            if parts[2] == "result" and job["status"] == "succeeded":
                return self._send(200, (RESULTS / f"{job['job_id']}.json").read_bytes())
            return self._send(409 if parts[2] == "result" else 404, {"error": "no result yet"})
        self._send(404, {"error": "route not found"})

    def do_POST(self) -> None:  # noqa: N802
        if self.path.rstrip("/") != "/jobs":
            return self._send(404, {"error": "route not found"})
        try:
            payload = json.loads(self.rfile.read(int(self.headers.get("content-length", 0)) or 0) or b"{}")
        except json.JSONDecodeError:
            return self._send(400, {"error": "body must be JSON"})
        job_type, params = payload.get("type"), payload.get("params", {})
        if not isinstance(job_type, str) or not re.match(r"^[a-z][a-z0-9-]{0,40}$", job_type) or not isinstance(params, dict):
            return self._send(400, {"error": "type (lowercase name) and params (object) are required"})

        job_id = str(uuid.uuid4())
        with _db() as conn:
            conn.execute("INSERT INTO jobs (job_id, type, status) VALUES (%s, %s, 'pending')", (job_id, job_type))
            try:
                PUBLISHER.publish({"job_id": job_id, "type": job_type, "params": params})
            except Exception as exc:  # broker down, queue full (reject-publish) or unroutable
                log.error("enqueue failed for %s: %s", job_id, exc)
                conn.execute(
                    "UPDATE jobs SET status = 'failed', error = 'could not enqueue', updated_at = now() WHERE job_id = %s",
                    (job_id,),
                )
                return self._send(503, {"error": "queue unavailable, retry later", "job_id": job_id})
        self._send(202, {"job_id": job_id, "status_url": f"/jobs/{job_id}"})


def serve() -> None:
    port = int(os.environ.get("PORT", "8080"))
    log.info("api listening on %s", port)
    ThreadingHTTPServer(("0.0.0.0", port), Api).serve_forever()


# --- worker -----------------------------------------------------------------------------------------

def run_job(job_type: str, job_id: str, params: dict) -> pathlib.Path:
    """The actual work. Replace with yours; it must be safe to run twice for the same job_id."""
    if job_type not in KNOWN_TYPES:
        raise ValueError(f"unknown job type {job_type!r}")
    out = RESULTS / f"{job_id}.json"
    tmp = out.with_suffix(".tmp")
    tmp.write_text(json.dumps({"job_id": job_id, "type": job_type, "params": params,
                               "finished_at": dt.datetime.now(dt.UTC).isoformat()}))
    tmp.replace(out)  # atomic: readers never see half a file
    return out


def work() -> None:
    db = _db()
    connection = _broker()
    channel = connection.channel()
    channel.basic_qos(prefetch_count=1)  # one job at a time per worker; scale with replicas

    def handle(ch, method, properties, body: bytes) -> None:
        try:
            msg = json.loads(body)
            job_id, job_type, params = msg["job_id"], msg["type"], msg.get("params", {})
            if not JOB_ID.match(job_id):
                raise ValueError("bad job_id")
        except (ValueError, KeyError, TypeError) as exc:
            log.error("malformed message, dead-lettering: %s", exc)
            ch.basic_reject(method.delivery_tag, requeue=False)  # straight to jobs.dlq
            return

        # Create the row if the producer did not (scheduled jobs) and claim it, unless it already succeeded.
        row = db.execute(
            "INSERT INTO jobs (job_id, type, status, attempts) VALUES (%s, %s, 'running', 1) "
            "ON CONFLICT (job_id) DO UPDATE SET status = 'running', attempts = jobs.attempts + 1, updated_at = now() "
            "WHERE jobs.status <> 'succeeded' RETURNING attempts",
            (job_id, job_type),
        ).fetchone()
        if row is None:
            log.info("job %s already succeeded, skipping duplicate", job_id)
            ch.basic_ack(method.delivery_tag)
            return

        try:
            result = run_job(job_type, job_id, params)
        except Exception as exc:
            failures = int((properties.headers or {}).get("x-delivery-count", 0))
            log.warning("job %s failed (earlier failures: %s): %s", job_id, failures, exc)
            db.execute("UPDATE jobs SET status = 'failed', error = %s, updated_at = now() WHERE job_id = %s",
                       (str(exc)[:500], job_id))
            # reject (not nack): since RabbitMQ 4.3 only reject counts towards the delivery limit. The queue
            # holds the message back (delayed retry, linear back-off) and dead-letters it after the limit.
            ch.basic_reject(method.delivery_tag, requeue=True)
            return

        db.execute("UPDATE jobs SET status = 'succeeded', result = %s, error = NULL, updated_at = now() WHERE job_id = %s",
                   (str(result), job_id))
        ch.basic_ack(method.delivery_tag)  # only after the result and the status are stored
        log.info("job %s succeeded", job_id)

    def on_message(ch, method, properties, body: bytes) -> None:
        try:
            handle(ch, method, properties, body)
        except Exception:  # database or broker trouble: leave, the message is redelivered after restart
            log.exception("worker cannot continue")
            connection.close()

    # On SIGTERM (docker stop, scale down) finish the job in hand, then leave; nothing is left half done.
    stopping = threading.Event()
    signal.signal(signal.SIGTERM, lambda *_: stopping.set())

    channel.basic_consume(QUEUE, on_message)
    log.info("worker consuming %s", QUEUE)
    while not stopping.wait(5):
        if not connection.is_open:
            sys.exit("broker connection lost")
        HEARTBEAT_FILE.touch()  # the healthcheck reads its age
    connection.close(timeout=100)  # cancels the consumer and waits for the job in hand
    log.info("worker stopped")


def enqueue(job_type: str) -> None:
    job_id = f"{job_type}:{dt.datetime.now(dt.UTC):%Y-%m-%d}"  # one job per period, whatever the retries
    publisher = Publisher()
    publisher.publish({"job_id": job_id, "type": job_type, "params": {}})
    publisher.close_unlocked()
    log.info("enqueued %s", job_id)


def healthcheck(kind: str) -> None:
    if kind == "worker":
        age = time.time() - HEARTBEAT_FILE.stat().st_mtime
        sys.exit(0 if age < 60 else 1)
    import urllib.request
    url = {"api": "http://127.0.0.1:8080/healthz", "scheduler": "http://127.0.0.1:9746/metrics"}[kind]
    sys.exit(0 if urllib.request.urlopen(url, timeout=3).status == 200 else 1)


if __name__ == "__main__":
    command = sys.argv[1] if len(sys.argv) > 1 else "serve"
    if command == "serve":
        serve()
    elif command == "work":
        work()
    elif command == "enqueue" and len(sys.argv) == 3:
        enqueue(sys.argv[2])
    elif command == "healthcheck" and len(sys.argv) == 3:
        healthcheck(sys.argv[2])
    else:
        sys.exit(__doc__)
