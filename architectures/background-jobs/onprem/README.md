# Background jobs on a single host

> **Scope.** This compose file is the *minimum viable* option of the case: one host, one broker, one PostgreSQL,
> Docker secrets. The larger on-premises options described in the case README (a three-node RabbitMQ cluster,
> workers on Kubernetes scaled by KEDA, `CronJob`s, Kueue for GPU jobs) reuse the same image and the same queue
> topology.

The API records a job as `pending` in PostgreSQL, publishes a message with publisher confirms and answers
`202 Accepted` with a status URL. A scheduler (supercronic) enqueues periodic jobs the same way. Workers take one
message at a time from a RabbitMQ quorum queue, write the result to a volume, mark the job `succeeded` and only then
acknowledge. A failing job is held back by the queue with a growing delay and, after five failed deliveries, moved to
`jobs.dlq`.

```
client ──HTTP 127.0.0.1:8080──▶ api (producer) ──INSERT pending──▶ postgres "jobs" table
                                   │ publish + confirm                     ▲ upsert running / succeeded
scheduler (supercronic, 1 replica) ┤                                       │
  "nightly-report:<UTC date>"      ▼                                       │
               rabbitmq: exchange "jobs" ──▶ quorum queue "jobs" ──▶ worker × N (prefetch 1) ──▶ volume "results"
                                              │ delayed retry 2 s, 4 s … (linear)
                                              └─ after 5 failed deliveries ──▶ DLX "jobs.dlx" ──▶ quorum queue "jobs.dlq"
   network "edge": api only ───────────────────────────────────────────────────────────────────────────────────
   network "backend" (internal: no internet): api, worker, scheduler, rabbitmq, postgres
```

## What gets created

| File | Purpose |
|---|---|
| `docker-compose.yml` | Services `api`, `worker` (2 replicas), `scheduler` (1 replica), `rabbitmq`, `postgres`; networks `edge` and internal `backend`; volumes `rabbitmq-data`, `postgres-data`, `results`; seven file-based secrets |
| `app/` | One small image for the three roles: `app.py serve` (API, stdlib HTTP server), `app.py work` (consumer), `app.py enqueue <type>` (used by the scheduler); supercronic binary verified by SHA-256 |
| `scheduler/crontab` | Periodic jobs, in UTC: `nightly-report` at 02:00 |
| `rabbitmq/rabbitmq.conf` | Definitions imported at boot, per-queue Prometheus metrics, disk and memory limits, consumer timeout |
| `rabbitmq/enabled_plugins` | `rabbitmq_prometheus`, `rabbitmq_shovel` (to replay the DLQ) |
| `postgres/initdb/10-schema.sh` | On first start: `jobs` database owned by a `NOLOGIN` role, `jobs` table, login roles `api` and `worker` with only the grants their code uses |
| `secrets/generate.sh` | Random passwords (kept if they exist) and `rabbitmq_definitions`: vhost, exchanges, queues, bindings, the retry/DLQ policy, users with salted SHA-256 password hashes and their permissions |
| `secrets/*.example` | Shape of each secret file; the real files are git-ignored by `secrets/.gitignore` |
| `monitoring/alerts.yml` | Prometheus rules: DLQ not empty, backlog high, queue not draining, no consumers, broker resource alarm, scheduled job not enqueued |
| `.env.example` | Non-secret settings: `PROJECT`, `API_PORT`, `APP_IMAGE`, `WORKER_REPLICAS` |

## Choices

- **RabbitMQ, not Celery on Valkey.** The case's first tier suggests Celery with Valkey for an MVP. This stack uses
  RabbitMQ because quorum queues give, natively, what the cloud stacks get from SQS, Service Bus and Pub/Sub: a
  replicated, persistent queue (nothing is lost on restart), a delivery limit and a dead-letter exchange. With
  Redis/Valkey a poison job is redelivered forever or dropped, depending on the client, and delivery depends on AOF
  settings and `visibility_timeout`. The worker is a plain consumer (`pika`), not Celery, so the message contract
  (`job_id`, `type`, `params`) is the same on every platform and any language can produce or consume it.
- **Retry with back-off and the DLQ live in the broker.** One policy on the `jobs` queue sets `delivery-limit: 5`,
  `delayed-retry-type: failed` with a linear delay from 2 s up to 60 s (RabbitMQ 4.3+), `dead-letter-exchange:
  jobs.dlx` with `at-least-once` dead-lettering (needs `overflow: reject-publish`), and `max-length: 100000` as a
  fuse: when the queue is full the broker refuses new messages and the API answers 503 instead of filling the disk.
  Policies, unlike queue arguments, can be changed without re-creating the queue. The worker rejects a failed
  delivery with `basic.reject`: since RabbitMQ 4.3 only `reject` counts towards the delivery limit, `nack` does not.
- **Idempotency.** Delivery is at least once. `job_id` is the primary key of `jobs` and the idempotency key: a uuid
  from the API, `<type>:<UTC date>` from the scheduler. The worker claims a job with one `INSERT … ON CONFLICT DO
  UPDATE … WHERE status <> 'succeeded'`, so a duplicate of a finished job is acknowledged and skipped, and results
  are written atomically (temp file + rename) under the job's id, so a re-run overwrites rather than duplicates.
- **One scheduler.** Two supercronic (or `celery beat`) replicas would enqueue every periodic job twice; the compose
  file pins `replicas: 1`. Even so, a duplicate (a manual re-run, a restart at the wrong second) is harmless thanks
  to the period key above. supercronic never overlaps runs of the same line. The scheduler only enqueues: the job
  inherits retries, the DLQ and the worker pool.
- **Least privilege, in the broker and in the database.** RabbitMQ users from the definitions file: `producer` (API)
  and `scheduler` can only write to the `jobs` exchange; `worker` can only read the `jobs` queue; none can declare
  or delete anything. `admin` is for the management API if you enable it; the CLI tools inside the container use
  the Erlang cookie and need no user. Importing definitions at boot means the default `guest` user and `/` vhost are
  never created. In PostgreSQL the API has `SELECT`, `INSERT` and `UPDATE` on `status`, `error`, `updated_at` only
  (to mark a job `failed` when the broker refused it); the worker has `SELECT`, `INSERT`, `UPDATE`; neither can
  delete or change the schema.
- **Secrets.** Passwords are Docker secret files read through `*_FILE` variables. The RabbitMQ definitions file holds
  salted hashes, not passwords, but it is still generated and git-ignored. Outside Swarm, Compose secrets are
  read-only bind mounts: the host file permissions are what protects them.
- **Results on a volume.** The `results` volume is read-write for workers and read-only for the API
  (`GET /jobs/<id>/result`). For an S3 API use Ceph RGW if you already run Ceph, or Garage on a single host; MinIO's
  community edition is no longer maintained and is not an option. Messages carry references, never the data.
- **Scaling on queue depth.** Compose cannot autoscale: set `WORKER_REPLICAS` or `docker compose up -d --scale
  worker=N`, guided by the `JobsBacklogHigh` alert. Scaling on depth, down to zero, is the Kubernetes path: KEDA's
  `rabbitmq` scaler on `jobs` with a `ScaledObject` (or a `ScaledJob` per message for long jobs), using the same
  image and definitions.
- **Visibility timeout.** A delivery not acknowledged within `consumer_timeout` (1 hour here) is returned to the
  queue. Keep it above your longest job. The worker processes one message at a time and its I/O thread keeps
  heartbeats flowing while a job runs; on `docker stop` it finishes the job in hand (up to `stop_grace_period`).
- **Hardening.** Only the API publishes a port, on loopback (put the reverse proxy from `web-app/onprem` in front).
  RabbitMQ and PostgreSQL sit on an `internal` network with no route out; workers and the scheduler too (attach the
  worker to `edge` if jobs call external APIs). `no-new-privileges`, all capabilities dropped and read-only root
  filesystems for the app containers and RabbitMQ, non-root users, CPU/memory limits, rotated local logs.
- **Pinned to minor versions.** `rabbitmq:4.4-alpine` (4.3 or later is required for delayed retry and the
  reject-only delivery count), `postgres:17-alpine`, `python:3.13-slim`, supercronic `v0.2.51`. Pin digests if you
  need reproducible pulls.
- **Left out:** TLS between containers (all on one host's private bridge; add it if the broker or database moves),
  backups (schedule `pg_dump` and copy the `results` volume off-host; the broker only holds pending work),
  Prometheus/Alertmanager themselves, the management UI, a completion notification (webhook) and high
  availability (a single host is a single point of failure).

## What drives the cost

One machine. 2 vCPU and 2 GB RAM run the stack at low volume: RabbitMQ needs about 200 MB idle, PostgreSQL and each
worker much less. Then disk for the PostgreSQL volume, the results (add a clean-up job for old results) and the
broker's queue segments during backlogs, and operations time: patching the host and images, restoring backups.

## Deploy

Prerequisites: a Linux host with Docker Engine and the Compose plugin (v2.24+) and `openssl`.

```bash
cp .env.example .env                # PROJECT, API_PORT, WORKER_REPLICAS
./secrets/generate.sh               # passwords and the RabbitMQ definitions in ./secrets (git-ignored)
docker compose up -d --build --wait

JOB=$(curl -s -X POST localhost:8080/jobs -H 'content-type: application/json' \
  -d '{"type":"report","params":{"month":"2026-11"}}' | python3 -c 'import sys,json; print(json.load(sys.stdin)["job_id"])')
curl -s localhost:8080/jobs/$JOB
curl -s localhost:8080/jobs/$JOB/result

docker compose exec scheduler python /app/app.py enqueue nightly-report   # run a periodic job now
```

The retry and DLQ settings are part of the definitions: `JOB_DELIVERY_LIMIT=10 ./secrets/generate.sh` and
`docker compose restart rabbitmq` apply a new policy (passwords are kept).

**Inspect and replay the DLQ.** Fix the cause first, then move every dead-lettered message back to `jobs` with a
one-off shovel that deletes itself when the DLQ is empty:

```bash
docker compose exec rabbitmq rabbitmqctl list_queues -p jobs name messages
docker compose exec rabbitmq rabbitmqctl set_parameter -p jobs shovel replay-dlq \
  '{"src-uri":"amqp:///jobs","src-queue":"jobs.dlq","src-delete-after":"queue-length","dest-uri":"amqp:///jobs","dest-exchange":"jobs","dest-exchange-key":"jobs"}'
```

**Alerts.** Run Prometheus attached to the `backend` network (`docker network connect <project>-background-jobs_backend
prometheus`), scrape `rabbitmq:15692` and `scheduler:9746`, and load `monitoring/alerts.yml`. RabbitMQ exports queue
depth, not the age of the oldest message; `JobsQueueNotDraining` is the proxy. To alert when a periodic job did not
finish in time, check the `jobs` table (`nightly-report:<today>` is `succeeded` by 03:00) from your SQL exporter.

## Checks

```bash
docker compose config -q
docker run --rm -v "$PWD/monitoring:/m:ro" --entrypoint promtool prom/prometheus:v3.5.0 check rules /m/alerts.yml
```

The stack was started from a clean copy: every service reached `healthy`; a `report` job succeeded and its result
was served by the API; a job of an unknown type was retried with growing delays (2, 4, 6, 8, 10 s) and landed in
`jobs.dlq` after the sixth delivery, and the shovel above moved it back; enqueuing `nightly-report` twice left one
row and one result; `guest` and the `/` vhost did not exist; `producer` could not consume or declare and `worker`
could not publish (403); with the broker stopped the API answered 503 at once, and after a broker restart the
workers reconnected and queued messages were still there; a temporary Prometheus on the `backend` network scraped
both targets and raised `JobsDeadLettered`.
