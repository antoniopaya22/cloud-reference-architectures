# Event-driven architecture on AWS

The orders function writes the order and an outbox row in one Aurora PostgreSQL transaction. A scheduled relay
publishes unsent outbox rows to a custom EventBridge bus, and one rule per consumer routes each event to that
consumer. Billing and notifications each have their own SQS queue, DLQ, Lambda and idempotency table.
Analytics uses no code: Data Firehose writes Parquet to S3 for Athena. One customer-managed KMS key encrypts
everything.

```
aws lambda invoke ──▶ Lambda "orders" ──Data API, one transaction──▶ Aurora PostgreSQL Serverless v2
                                                                       orders + outbox (published_at IS NULL)
EventBridge Scheduler ──▶ Lambda "relay" ──SELECT … FOR UPDATE SKIP LOCKED──┘
                              │ PutEvents (source acme.orders, detail-type order.created, detail = envelope)
                              ▼
                 EventBridge bus "acme-<env>-events" (KMS) ── archive (replay) · schema registry
        ┌────────────────────┼─────────────────────────────┐
  rule billing         rule notifications            rule analytics (every type/version)
  (detail.version [1]) (detail.version [1])                │ input_path $.detail
        ▼                    ▼                             ▼
  SQS billing ─▶ DLQ   SQS notifications ─▶ DLQ      Data Firehose ─▶ S3 (Parquet, dt=YYYY-MM-DD) ◀─ Athena
        ▼                    ▼                             │ delivery failures ─▶ DLQ analytics
  Lambda billing       Lambda notifications ─▶ SES
  DynamoDB charges     DynamoDB markers (TTL)
                CloudWatch alarms (any DLQ > 0, consumer lag, relay errors) ─▶ SNS (KMS)
```

## What gets created

| File | Resources |
|---|---|
| `stack/network.tf` | VPC with two private subnets for the database only (no internet gateway, NAT or endpoints), locked default security group, VPC flow logs (rejected traffic) |
| `stack/data.tf` | Aurora PostgreSQL Serverless v2 cluster with the **RDS Data API** (RDS-managed master secret, KMS, TLS forced, logs exported, scale to 0 ACU when `db_min_acu = 0`), its instances, and one Secrets Manager login per component (`orders`, `relay`), written with `secret_string_wo` |
| `stack/functions.tf` | The four Lambda functions packaged from `src/` (`orders`, `relay`, `billing`, `notifications`): arm64, X-Ray, JSON logs in KMS-encrypted log groups, a concurrency cap on each. Also the relay schedule (EventBridge Scheduler, KMS) and its async invoke config, which drops stale runs |
| `stack/bus.tf` | Custom event bus (KMS), archive of every event for replay (KMS), schema registry with the `order.created` v1 JSON Schema (`stack/schemas/`), one rule + SQS target per Lambda consumer with retry policy and DLQ |
| `stack/consumers.tf` | Per consumer: SQS queue (KMS, redrive to its DLQ after `consumer_max_receive_count`), DLQ (14 days), redrive-allow policy, queue policies that admit only that consumer's rule over TLS, DynamoDB idempotency table (KMS, PITR), SQS event source mapping with partial batch failures and maximum concurrency. Also the SES identity when `notification_email` is set |
| `stack/analytics.tf` | Lake bucket (KMS with bucket key, versioned, TLS only, lifecycle), Glue database and `events` table with partition projection, Athena workgroup (enforced, KMS results, 10 GB scan cutoff), Data Firehose stream with Parquet conversion and daily prefixes, analytics rule (envelope only) with its own DLQ, and the Firehose and EventBridge→Firehose roles |
| `stack/iam.tf` | One role per function and one for the scheduler, each limited to this stack's resources (see Choices) |
| `stack/alarms.tf` | SNS alarm topic (KMS, optional e-mail), an alarm per DLQ (billing, notifications, analytics) at the first message, an alarm when a consumer's oldest message gets too old, and an alarm on relay errors |
| `stack/kms.tf` | Stack key with yearly rotation. Its key policy lets CloudWatch Logs (this stack's log groups), EventBridge and CloudWatch alarms (this account) use it |
| `src/` | `orders.py`, `relay.py`, `billing.py`, `notifications.py` plus two helpers: `data_api.py` (one transaction over the Data API) and `consumer.py` (the batch loop). Only `boto3` from the runtime, nothing to vendor |
| `db/bootstrap.py` | One-off: creates the `orders` and `outbox` tables and the `orders` and `relay` roles with their grants, as the master user through the Data API |

## Choices

- **Aurora PostgreSQL + transactional outbox (main), DynamoDB Streams + EventBridge Pipes (cheaper
  variant).** An existing relational orders service is the common case, and it matches the case diagram. The
  outbox row and the order commit together or not at all. Aurora Serverless v2 pauses at 0 ACU in `dev`, so an
  idle environment costs only storage. The serverless variant replaces Aurora, the relay and its schedule with:
  1. a `TransactWriteItems` that writes the order and an outbox item;
  2. a DynamoDB stream on the outbox table;
  3. an EventBridge Pipe (stream → bus, with a filter on `INSERT` and an input transformer that builds the
     envelope).

  There is no polling and no fixed cost, and the "relay" is managed. The price: DynamoDB data modelling for
  the orders themselves, and stream records kept for only 24 hours. Choose it for a new service with no SQL
  needs.
- **The RDS Data API instead of a VPC.** The functions run SQL over HTTPS, authorised with IAM plus a Secrets
  Manager login. They need no VPC, ENIs, NAT, VPC endpoints or PostgreSQL driver to package. The database
  security group has no inbound rule at all. Each component has its own PostgreSQL role: `orders` can only
  `INSERT`, and `relay` can only read the outbox, set `published_at` and purge old rows. Each role's password
  is generated ephemerally and written with `secret_string_wo`, so it never reaches the state. `db/bootstrap.py`
  sets it in PostgreSQL as a SCRAM-SHA-256 verifier, so neither the SQL nor the DDL log contains it. To rotate,
  bump `db_password_version` and run the script again. The Data API adds a few ms per statement and limits
  results to 1 MB, which is fine for an outbox.
- **The orders service is a Lambda, not ECS Fargate.** The diagram's orders service is your application. Here
  it is one function (`src/orders.py`) that you invoke with the AWS CLI, so the sample stays small and has no
  public endpoint. Behind an API Gateway or on ECS the code is the same transaction.
- **Relay: a scheduled Lambda.** EventBridge Scheduler starts it and reserved concurrency 1 keeps a single
  relay running.
  - `prod`: starts every minute and keeps polling for `relay_poll_seconds` (50 s), so latency is about 1 s.
  - `dev`: drains once every 10 minutes, which lets Aurora pause.

  `FOR UPDATE SKIP LOCKED` would let several relays run safely; one is enough. If the relay dies after
  `PutEvents` and before `COMMIT`, the rows go out again: delivery is at-least-once by design. The case diagram
  uses an always-on ECS service instead, which costs a task-hour around the clock plus networking. Use
  CDC (Debezium → Kinesis → EventBridge Pipes) when polling latency or load on the table starts to matter.
- **Envelope and versioning.** The relay publishes `source = <project>.orders`, `detail-type = <type>` and
  `detail` = the envelope from the outbox: `{id, type, version, source, occurred_at, key, data}`.
  - Within a version, changes are additive only.
  - A breaking change is a new `version` that the orders service publishes alongside the old one.
  - Each consumer's rule lists the versions it understands (`detail.version`), so consumers move one at a time.

  The schema registry (`aws_schemas_schema`, JSON Schema draft 4) is the published contract and generates code
  bindings. EventBridge does not validate against it.
- **One queue and one DLQ per consumer.** EventBridge → SQS → Lambda, not EventBridge → Lambda.
  - If billing is slow or broken, only billing's queue grows; notifications and analytics carry on.
  - The ESM `maximum_concurrency` caps each consumer, and reserved concurrency is set to the same value, so
    Lambda never throttles messages back into the queue.
  - `ReportBatchItemFailures` retries only the failed messages.
  - After `consumer_max_receive_count` deliveries a message moves to that consumer's DLQ (kept 14 days). Fix the
    cause, then `aws sqs start-message-move-task`. EventBridge delivery failures (for example a queue policy
    mistake) also land in the consumer's DLQ.
- **Idempotency: the dedup key is the envelope `id`.** It is the outbox `event_id`, the same on every relay
  retry and every redelivery. Never use the SQS message ID or the EventBridge event ID, which change on each
  publish.
  - **billing:** the DynamoDB table is the ledger. `PutItem` with `attribute_not_exists(event_id)` records the
    charge exactly once, because the conditional write *is* the side effect.
  - **notifications:** writes a marker the same way (TTL 14 days, longer than any redelivery), then sends, and
    deletes the marker if sending fails. A crash between marker and send loses that one e-mail; swap the order
    if a duplicate e-mail is the lesser evil.
  - **analytics:** at-least-once in S3; deduplicate in queries (`SELECT DISTINCT` or `row_number() OVER
    (PARTITION BY id)`).
- **Ordering.** EventBridge does not guarantee order, and nothing here depends on it: every event is a
  self-contained fact. If per-order ordering matters, publish to an **SNS FIFO topic with SQS FIFO queues**,
  using `MessageGroupId = key` (the order ID) and `MessageDeduplicationId = id`. You keep the fan-out, get order
  per order and get deduplication within 5 minutes, at a lower throughput and with FIFO pricing. Amazon MSK is
  the option when you also need long replay.
- **Analytics without a consumer function.** A rule sends `$.detail` (the envelope) to Data Firehose. Firehose
  converts it to Snappy Parquet with the Glue table schema and writes daily prefixes (`events/dt=YYYY-MM-DD/`).
  Partition projection lets Athena prune by `dt` with no crawler. Format conversion needs a 64 MB buffer, so
  files are written every `analytics_buffer_seconds` at low volume.
- **Notifications through SES.** With `notification_email` set, the stack creates that SES identity (confirm the
  verification e-mail) and the role may send only from that address. In the SES sandbox the sample sends to
  the same address. Events carry the customer ID, not personal data: a real consumer looks the address up.
  Unset, the consumer only logs.
- **Encryption.** One stack key encrypts:
  - the Aurora storage, Performance Insights and the master secret;
  - both component secrets;
  - the bus, the archive and the schedule;
  - every queue and DLQ, and both DynamoDB tables;
  - the Firehose stream, the lake bucket and Athena results;
  - the alarm topic and every log group.

  KMS permissions in roles are scoped with `kms:ViaService`. Data API, EventBridge, SQS, DynamoDB and S3 calls
  are TLS-only; queues and the bucket deny plain HTTP.
- **Least privilege per component.**
  - `orders`: Data API on this cluster and its own secret only.
  - `relay`: Data API, its own secret, and `events:PutEvents` on this bus with `events:source = <project>.orders`.
  - `billing`: its queue and `PutItem` on its table.
  - `notifications`: its queue, `PutItem`/`DeleteItem` on its table and `ses:SendEmail` from its identity.
  - The scheduler can invoke the relay. The Firehose role can write `events/` and `errors/` and read the table
    schema; the EventBridge role can put records into that one stream.
  - Every role carries `permissions_boundary_arn` when given.
- **Left out:** an HTTP API in front of `orders`, CDC, the Athena views, cross-account bus targets, AWS Backup,
  and the CI identity (`architectures/iam-keyless-ci`). Lambda reserved concurrency needs an account limit
  above the default 10 for new accounts (`dev` reserves 10 in total).

## What drives the cost

Fixed:
- Aurora: `prod` keeps 0.5 ACU minimum on two instances; `dev` pauses to 0 and costs storage only.
- The KMS key.
- The relay: `prod` runs it about 50 s of every minute (about 540,000 GB-s a month at 256 MB on arm64, a few
  dollars). It is the price of 1-second latency; lower `relay_poll_seconds` or raise the schedule to cut it.

Variable:
- EventBridge: per event published and per archive GB.
- SQS requests; long polling and 5-second batching keep them low.
- Lambda duration × memory.
- DynamoDB writes.
- Firehose: per GB ingested plus format conversion.
- S3 storage.
- Athena: per TB scanned (Parquet and daily partitions keep it small).
- Log ingestion.

With no traffic, `dev` costs little more than the key, storage and the schedule.

## Deploy

Prerequisites: Terraform ≥ 1.11, Python 3.11+ with `boto3` for the bootstrap, an AWS account, and either your
own credentials or the CI role created by `architectures/iam-keyless-ci/aws`.

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # set aws_account_id (optionally notification_email, alarm_email)
terraform init -backend-config=bucket=<state-bucket>
terraform plan -out tfplan
terraform apply tfplan

# once: tables, roles and grants (and again after bumping db_password_version)
terraform output -json | python3 ../../db/bootstrap.py

# create an order, publish now instead of waiting for the schedule, and look at the consumers
aws lambda invoke --function-name "$(terraform output -raw orders_function_name)" \
  --cli-binary-format raw-in-base64-out --payload '{"customer_id":"c-42","amount_cents":1999,"currency":"EUR"}' /dev/stdout
aws lambda invoke --function-name "$(terraform output -raw relay_function_name)" /dev/stdout
aws dynamodb scan --table-name "$(terraform output -json consumer_table_names | jq -r .billing)"

# replay the last hour from the archive into the bus (every rule receives it again; consumers deduplicate)
aws events start-replay --replay-name "manual-$(date +%s)" \
  --event-source-arn "arn:aws:events:<region>:<account>:archive/acme-dev-events" \
  --destination Arn="arn:aws:events:<region>:<account>:event-bus/acme-dev-events" \
  --event-start-time "$(date -u -d '-1 hour' +%FT%TZ)" --event-end-time "$(date -u +%FT%TZ)"
```

Query the lake in the Athena console with the `athena_workgroup` output:
`SELECT dt, count(DISTINCT id) FROM <glue_database>.events GROUP BY dt`.

`prod` differs only in sizes and protections:
- a reader instance, 0.5–8 ACU and 14 days of backups;
- the relay polling every second;
- higher concurrency caps;
- 365-day archive and logs;
- deletion protection on the database (with a final snapshot) and on the consumer tables;
- no `force_destroy` on the lake bucket or the Athena workgroup.

## Checks

```bash
../../../scripts/check.sh architectures/event-driven/aws   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with mocked AWS and random providers. Without an account, it verifies:
- names;
- each consumer's own queue, DLQ and DLQ alarm, plus EventBridge delivery DLQs;
- consumer roles limited to their own queue and table, billing limited to `PutItem`, and no SES permission
  without an identity;
- orders and relay reading only their own login, and only the relay publishing;
- the stack key on bus, archive, topic, queues, tables, database, Firehose and bucket;
- the Data API with an RDS-managed master password, no public instances and deletion protection;
- a single relay;
- scaling to 0 in dev;
- the permissions boundary on every role;
- input validation.

The schema and grants in `db/bootstrap.py` and its SCRAM verifiers were also checked against a local
PostgreSQL 17: password login works, `orders` cannot read the outbox, and `relay` can lock, mark and purge it
but cannot change payloads or read orders.
