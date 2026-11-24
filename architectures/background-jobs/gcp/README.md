# Queues and background jobs on GCP

A producer (Cloud Run function) and Cloud Scheduler publish jobs to Pub/Sub; a push subscription delivers each
one to a worker (Cloud Run function) with an OIDC token, retries failures with exponential back-off and moves a
message to a dead-letter topic after N attempts. Results go to Cloud Storage, job status to Firestore, and one
customer-managed Cloud KMS key encrypts the topics, the buckets and the database.

```
caller ──ID token──▶ function "jobs-api" ──publish──▶ topic "jobs" ◀──publish── Cloud Scheduler (cron, UTC)
  202 + /jobs/{id}    │ status: pending           │
                      ▼                           ▼ push subscription (OIDC, back-off, ack deadline = job timeout)
                 Firestore "jobs" ◀──status── function "jobs-worker" (internal ingress, 0..max instances)
                 (PITR, TTL, CMEK)                │ results/<job_id>.json (create-only)
                                                  ▼
                                    bucket "results" (CMEK, lifecycle)
   after max_delivery_attempts ──▶ topic "jobs-dlq" ──▶ subscription "jobs-dlq" (kept for replay) ──▶ alert
```

## What gets created

| File | Resources |
|---|---|
| `stack/queue.tf` | Topics `jobs` and `jobs-dlq` (CMEK, storage pinned to the region), push subscription to the worker (OIDC, retry policy, dead-letter policy, never expires), pull subscription that keeps dead letters, the Pub/Sub service agent's publisher/subscriber grants needed for dead-lettering |
| `stack/functions.tf` | Producer and worker functions packaged from `src/`, source bucket (CMEK, versioned, expiring), Artifact Registry repository for their images with cleanup policies |
| `stack/schedule.tf` | Cloud Scheduler job that publishes `{"type": "nightly-report"}` to `jobs` on a cron schedule in an explicit time zone |
| `stack/data.tf` | Results bucket (CMEK, private, versioned, expiry and soft delete), Firestore Native database for job status (PITR, delete protection per environment, CMEK) with a TTL on `expire_at` |
| `stack/iam.tf` | Producer, worker, push and build service accounts and their grants (see Choices) |
| `stack/kms.tf` | Key ring and key in the stack's region, 90-day rotation; encrypter/decrypter for the Pub/Sub, Cloud Storage and Firestore service agents |
| `stack/monitoring.tf` | Alert policies on the oldest unacked job's age and on any message in the dead-letter subscription; optional e-mail channel |
| `stack/main.tf` | Required APIs (left enabled on destroy) |
| `src/` | `api` (`POST /jobs`, `GET /jobs/{id}`, `GET /health`) and `worker` (push endpoint) |

## Choices

- **Push to Cloud Run, and what "scales on the queue" means here.** With push, Cloud Run scales on concurrent
  requests, not on backlog: Pub/Sub's push flow control starts slowly, raises the delivery rate while the worker
  answers 2xx and slows it down on errors. Queue depth is not the signal; `worker_max_instances ×
  worker_concurrency` is the hard cap on jobs in flight, and when it is reached Cloud Run answers 429 and Pub/Sub
  backs off. Every one of those 429s counts as a delivery attempt, so under a long overload healthy jobs can
  reach the dead-letter topic: size the cap for your peak and keep `max_delivery_attempts` above the default
  in production (10 here).
- **The pull alternative.** The GA provider (8.12) has `google_cloud_run_v2_worker_pool`: always-on instances
  that pull from a subscription, with fine-grained concurrency and no request timeout. Worker pools do not
  autoscale on queue depth by themselves; you add the Cloud Run external metrics autoscaler (CREMA, built on
  KEDA) or adjust the instance count yourself. That is the "autoscaled workers" tier of the case; this stack is
  the "local queue or serverless" one, which scales to zero with nothing to run.
- **HTTP functions plus our own subscription, not an Eventarc trigger.** A Pub/Sub `event_trigger` creates a
  subscription that Eventarc manages, so its dead-letter policy, back-off and ack deadline are not yours to set.
  Here the worker is an HTTP function and the stack owns the push subscription.
- **One timeout.** `job_timeout_seconds` is both the worker timeout and the ack deadline (push allows at most
  600 s): if the worker could run longer than the deadline, Pub/Sub would redeliver a job that is still running.
  Longer jobs belong in Cloud Run jobs or Batch (see the case README).
- **Least privilege.** The producer can only publish to `jobs` (topic-level `pubsub.publisher`) and use this
  stack's Firestore database. The worker has no Pub/Sub role at all, because push delivers the message and the
  HTTP status acks it; it can use the same database and only *create* objects in the results bucket
  (`storage.objectCreator`: no read, list, overwrite or delete). A dedicated push identity may only invoke the
  worker. `datastore.user` grants carry an IAM condition on this database. The producer has no `allUsers`
  binding: only `api_invoker_members` may call it. Cloud Scheduler publishes as its own service agent, whose
  default role already includes `pubsub.topics.publish`, so it gets no extra grant.
- **Worker reachable only from inside.** Its ingress is internal-only; Pub/Sub push from the same project (or
  VPC Service Controls perimeter) counts as internal traffic for Cloud Run, and the OIDC token is checked on
  top of that.
- **Idempotency.** The message carries the job id, which is the idempotency key: a UUID from the producer, or
  `<type>:<YYYY-MM-DD>` (publish date, UTC) for scheduled jobs, so a second trigger on the same day is a no-op.
  The worker skips jobs already `succeeded` and writes the result with `if_generation_match=0`, so a retry after
  a crash never overwrites a result. Two deliveries of the same message at the very same moment could both run
  the job body: if your job has external side effects, take a lease in a Firestore transaction first.
- **Dead letters are kept.** A topic without subscriptions drops what it receives, so `jobs-dlq` has a pull
  subscription that holds dead letters for `dead_letter_retention_days`. Replay is: pull, fix the cause, publish
  again to `jobs`. The attempt count Pub/Sub reports is approximate, which the docs state.
- **Firestore, not Cloud SQL, for status.** The case diagram shows PostgreSQL for job status. A status record is
  one document read and written by key; Firestore needs no instance, no VPC and no connection pooling, costs
  nothing when idle and scales with the workers. A TTL policy deletes status records when their results expire.
  Use Cloud SQL if you need to join job status with relational data you already keep there.
- **Cloud Run functions, not Cloud Run services with your own images.** Terraform uploads `src/` and Cloud Build
  builds it, like the other GCP stacks, with no container pipeline to run first. Both run as Cloud Run services
  underneath, so moving to your own image changes only how the code is deployed.
- **CMEK where it protects data.** Topics, results, source archives and the database use the stack key (90-day
  rotation). The image repository and Cloud Logging stay on Google-managed keys (see the serverless-api case for
  why).
- **Alerts.** The age of the oldest unacked job tells you the worker is down, failing or capped; any message in
  the dead-letter subscription needs a person. Set `alert_email` or attach your own channels to the two policies.
  Left out: an alert when an expected scheduled run has not succeeded on time (a log-based or Firestore check).

## What drives the cost

Pub/Sub throughput (per TiB published and delivered, with a monthly free allotment), worker and producer
vCPU-seconds and GiB-seconds while they handle requests, Cloud Build minutes when the code changes, Firestore
document reads and writes, results storage, Cloud Scheduler jobs (three per billing account are free), log
ingestion above the free allotment and a few cents per month per key version. With an empty queue the stack
costs close to nothing: both functions scale to zero.

## Deploy

Prerequisites: Terraform ≥ 1.11, a GCP project with billing, `gcloud`, and an identity that can apply it (your own
or the CI identity from `architectures/iam-keyless-ci/gcp`) with permission to enable services, create service
accounts, IAM bindings, KMS keys, topics, subscriptions, scheduler jobs, buckets, Artifact Registry repositories,
Firestore databases, alert policies and functions, and `iam.serviceAccountUser` on the service accounts the stack
creates.

Firestore and Pub/Sub encrypt with the key through their service agents, which Terraform's GA provider cannot
create. Create them once per project before the first apply:

```bash
gcloud beta services identity create --service=firestore.googleapis.com --project=<project-id>
gcloud beta services identity create --service=pubsub.googleapis.com --project=<project-id>
```

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # set gcp_project_id, api_invoker_members (e.g. user:you@example.com)
terraform init -backend-config=bucket=<state-bucket>
terraform plan -out tfplan
terraform apply tfplan

API=$(terraform output -raw api_url); TOKEN=$(gcloud auth print-identity-token)
curl -s -X POST "$API/jobs" -H "Authorization: Bearer $TOKEN" -H 'content-type: application/json' \
  -d '{"type":"report","params":{"month":"2026-11"}}'                      # 202 {"job_id": …, "status_url": …}
curl -s "$API/jobs/<job_id>" -H "Authorization: Bearer $TOKEN"              # pending → running → succeeded
# a poison message: retried with back-off, then dead-lettered
gcloud pubsub topics publish "$(terraform output -raw jobs_topic)" --message '{"job_id":"poison-1","type":"nope"}'
gcloud pubsub subscriptions pull "$(terraform output -raw dead_letter_subscription)" --limit 5   # after 5 attempts
gcloud scheduler jobs run <project>-dev-nightly-report --location europe-west1                     # trigger the cron now
```

Cloud Run reserves some paths ending in `z` on `run.app` URLs, so the health check is `GET /health`.

`prod` differs only in sizes and protections: more worker instances and concurrency, a 600 s job timeout,
10 delivery attempts, 90-day results, 14-day dead-letter retention, delete protection on the database and a
results bucket that cannot be destroyed with objects in it.

## Checks

```bash
../../../scripts/check.sh architectures/background-jobs/gcp   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked Google provider: names (including the 30-character service
account limit), dead-lettering after N attempts with back-off and OIDC push, ack deadline equal to the worker
timeout, scale to zero, internal-only worker, no producer invokers by default, least privilege (producer only
publishes to `jobs`, worker has no Pub/Sub role and only creates objects in the results bucket, Firestore grants
conditioned on this database, only the push identity invokes the worker), CMEK on topics, bucket and database,
key rotation, production protections, the schedule and the two alerts, and input validation are verified
without a project.
