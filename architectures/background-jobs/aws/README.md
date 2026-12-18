# Queues and background jobs on AWS

SQS with a dead-letter queue, a Lambda worker behind an SQS event source mapping, EventBridge Scheduler for
periodic work, S3 for results and DynamoDB for job status. One customer-managed KMS key encrypts the queues, the
table, the bucket, the schedule payload, the alarm topic and the logs.

```
caller ──SigV4──▶ Lambda "producer" (function URL, IAM auth) ──PutItem pending──▶ DynamoDB "jobs" ◀──UpdateItem──┐
                    │ SendMessage                                                  (status, TTL, PITR)         │
                    ▼                                                                                            │
EventBridge Scheduler ──SendMessage──▶ SQS "jobs" ──event source mapping──▶ Lambda "worker" ──PutObject──▶ S3 "job-results"
 (cron, UTC, job_id =                   │  visibility = 6 × worker timeout       │ batches, partial failures,     (results/<job_id>.json,
  nightly-report:<scheduled-time>)      │  after 5 receives                      │ maximum concurrency            expiry)
        └── run not enqueued ──────────▶ SQS "jobs-dlq" (14 days) ──▶ CloudWatch alarms ──▶ SNS (KMS)
                                          DLQ not empty · oldest job age
```

## What gets created

| File | Resources |
|---|---|
| `stack/queue.tf` | Jobs queue (long polling, visibility derived from the worker timeout, redrive after `max_receive_count`), DLQ (14-day retention, redrive allowed only from the jobs queue), TLS-only queue policies |
| `stack/functions.tf` | Producer function and its IAM-authenticated function URL; worker function; SQS event source mapping with `ReportBatchItemFailures`, maximum concurrency and event-count metrics; log groups |
| `stack/schedule.tf` | Schedule group and the `nightly-report` schedule: cron in UTC, enqueues a message whose `job_id` is the scheduled time, retries, DLQ |
| `stack/data.tf` | DynamoDB status table (on-demand, PITR, TTL, stack key); results bucket (SSE-KMS with bucket key, versioning, expiry, public access blocked, TLS only) |
| `stack/iam.tf` | Producer, worker and scheduler roles, each with its permissions boundary and only what its code does |
| `stack/alarms.tf` | SNS topic (stack key), optional e-mail subscription, alarms on DLQ depth and on the age of the oldest job |
| `stack/kms.tf` | Stack key with yearly rotation, usable by CloudWatch Logs for this stack's log groups and by CloudWatch alarms for the topic |
| `src/` | `producer.py` (`POST /jobs`, `GET /jobs/{id}`) and `worker.py` (idempotent per `job_id`, partial batch responses) |

## Choices

- **Lambda worker for the minimum tier.** The event source mapping polls the queue, scales pollers and invocations
  with the backlog and stops invoking when the queue is empty, so idle cost is zero. Jobs must finish within the
  worker timeout (15 minutes at most).
- **ECS Fargate for long or heavy jobs (not built here).** The case's "autoscaled workers" tier uses Fargate; this
  stack keeps Lambda in `prod` too and only raises its limits, because the sample jobs are short and the rest of
  the design does not change with the executor. For jobs that last longer than 15 minutes or need more
  memory than Lambda, run the same worker code as an ECS service on Fargate (Graviton, Fargate Spot where jobs are
  idempotent) and scale it with target tracking on a custom metric *backlog per task*
  (`ApproximateNumberOfMessagesVisible / running tasks`) against the number of messages one task can clear within
  your latency target. The queue, DLQ, scheduler, table and bucket stay exactly as they are.
- **Maximum concurrency on the event source mapping, not reserved concurrency.** `scaling_config.maximum_concurrency`
  stops the pollers from invoking more workers, so messages simply wait in the queue. Reserved concurrency on an SQS
  worker throttles invocations instead, and throttled messages come back with an extra receive count and can be
  dead-lettered without ever running.
- **Visibility timeout derived from the worker timeout.** Six times the timeout plus the batching window, as AWS
  recommends, so a slow job is not handed to a second worker while the first is still on it.
- **Partial batch responses.** The worker returns the IDs of the messages that failed; only those become visible
  again, so one bad job does not retry the whole batch.
- **Idempotency by `job_id`.** SQS delivers at least once. The worker marks a job `running` with a conditional
  update that fails if it already `succeeded`, so a duplicate delivery does nothing. Scheduled runs use
  `nightly-report:<aws.scheduler.scheduled-time>` as their `job_id`, so a run the scheduler sends twice is
  processed once.
- **The scheduler only enqueues.** It never runs the job, so periodic jobs get the same retries, DLQ and scaling as
  any other. A run that cannot be enqueued after its retries goes to the same DLQ (the scheduler's execution role
  sends it), so it never goes missing silently. Schedules run in UTC unless you set `schedule_timezone`.
- **Least privilege per component.** The producer may `SendMessage` and create/read job records; the worker may
  receive and delete messages, update records and `PutObject` under `results/` only; the scheduler may only send.
  Nobody but the event source mapping (with the worker's role) consumes the queue.
- **Producer as a function URL with IAM auth.** The smallest entry point that is not public: callers sign
  requests with SigV4. For browser or partner clients put API Gateway with a JWT authorizer in front (see the
  serverless-api case).
- **Standard queue, not FIFO.** Higher throughput and lower cost; idempotent workers make ordering and
  de-duplication unnecessary for independent jobs.
- **One key for everything, with fewer KMS calls.** The queues reuse data keys for an hour and the bucket uses an
  S3 bucket key, which keeps KMS request charges low.
- **Results and records expire.** Results are temporary output: an S3 lifecycle rule expires them, and a DynamoDB
  TTL removes old job records. Raise `results_retention_days` and `status_retention_days` for what you must keep.
- **No VPC.** The functions only talk to AWS APIs; a VPC would add NAT or endpoint cost for nothing.

## What drives the cost

SQS requests (each receive, including the poller's long polls, and each delete), Lambda invocations and duration ×
memory, DynamoDB write and read request units, S3 storage and PUT requests, KMS requests, log ingestion, and the
monthly fee of the key. With an empty queue the event source mapping still long-polls, which costs a few
requests per minute; everything else is close to zero. EventBridge Scheduler's free tier covers a daily schedule.

## Deploy

Prerequisites: Terraform ≥ 1.11, an AWS account, and either your own credentials or the CI role created by
`architectures/iam-keyless-ci/aws`. The identity that applies needs `kms:DescribeKey`, `kms:GenerateDataKey` and
`kms:Decrypt` on the stack key (granted through IAM: the key policy delegates to the account), because EventBridge
Scheduler encrypts the schedule payload with the caller's permissions.

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # set aws_account_id (and alarm_email)
terraform init -backend-config=bucket=<state-bucket>
terraform plan -out tfplan
terraform apply tfplan

# The function URL takes SigV4-signed requests (your credentials need lambda:InvokeFunctionUrl and lambda:InvokeFunction).
URL=$(terraform output -raw producer_url)
SIGN=(--aws-sigv4 "aws:amz:eu-west-1:lambda" --user "$AWS_ACCESS_KEY_ID:$AWS_SECRET_ACCESS_KEY" -H "x-amz-security-token: $AWS_SESSION_TOKEN")
curl -s "${SIGN[@]}" -X POST "${URL}jobs" -H 'content-type: application/json' -d '{"type":"report","params":{"day":"2026-11-24"}}'
curl -s "${SIGN[@]}" "${URL}jobs/<job_id>"
aws s3 ls "s3://$(terraform output -raw results_bucket)/results/"
```

A job with an unknown `type` fails on every delivery and lands in the DLQ after five receives, which fires the
DLQ alarm. Once the cause is fixed, move the messages back with
`aws sqs start-message-move-task --source-arn <dlq-arn>` (it returns them to the jobs queue).

`prod` differs only in sizes and protections: more worker memory, a 5-minute job timeout, bigger batches with a
batching window, up to 50 concurrent workers, 90-day results and records, 365-day log retention and deletion
protection on the table and the bucket.

## Checks

```bash
../../../scripts/check.sh architectures/background-jobs/aws   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked AWS provider: names, the redrive after five receives and the
redrive allow policy, the visibility timeout, partial batch responses and maximum concurrency, least privilege per
role (the producer cannot receive, the worker cannot send and may only write under `results/`, the scheduler may
only send), the stack key on every queue, table, bucket, schedule and topic, the period-keyed schedule with its
DLQ, both alarms, the permissions boundary on every role and input validation are verified without an account.
