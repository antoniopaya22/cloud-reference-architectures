# Event-driven architecture on GCP

The orders function writes the order and an outbox row in one Cloud SQL transaction. A Cloud Run job started by
Cloud Scheduler publishes the outbox to a Pub/Sub topic that validates every event against an Avro schema. Each
consumer has its own subscription and its own dead-letter topic: billing and notifications are Cloud Run functions
reached by authenticated push, and analytics is a BigQuery subscription with no code at all. One customer-managed
Cloud KMS key encrypts the database, the topics, the analytics table and the consumers' Firestore databases.

```
caller (IAM: run.invoker) ──▶ Cloud Run function "orders" ──Direct VPC egress──▶ Cloud SQL PostgreSQL 18
                                  one transaction: INSERT orders + INSERT outbox    (private IP, TLS, IAM login, CMEK)
                                                                                          ▲
Cloud Scheduler (every minute) ──▶ Cloud Run job "relay" ── SELECT … FOR UPDATE SKIP LOCKED┘
                                       │ publish (ordering_key = order id), then UPDATE published_at
                                       ▼
                     Pub/Sub topic "orders" (Avro schema, JSON encoding, CMEK, retention for replay)
        ┌──────────────────────────────┼───────────────────────────────────────┐
        ▼                              ▼                                       ▼
 sub "billing" (push, OIDC,     sub "notifications" (push, OIDC,      sub "analytics" (BigQuery subscription,
 ordered, filter on type)       ordered, filter on type)              topic schema + metadata columns)
        │ ×5 ──▶ DLQ topic             │ ×5 ──▶ DLQ topic                       │ ×5 ──▶ DLQ topic
        ▼                              ▼                                       ▼
 function "billing"             function "notifications" ──▶ SendGrid  BigQuery table order_events
 (internal ingress)             (internal ingress)            (optional)  (partitioned by publish_time, CMEK)
        ▼                              ▼
 Firestore "<name>-billing"     Firestore "<name>-notifications"     Cloud Monitoring: DLQ backlog, lag, relay failures
```

## What gets created

| File | Resources |
|---|---|
| `stack/network.tf` | VPC with one subnet (Direct VPC egress of the orders function and the relay) with flow logs, Private Service Access range and peering for Cloud SQL, a logged deny-all ingress rule |
| `stack/data.tf` | Cloud SQL PostgreSQL 18 (private IP only, `ENCRYPTED_ONLY`, IAM auth flag, PITR, pgAudit, CMEK), database `orders`, IAM users for the orders function, the relay and the admins; one Firestore Native database per coded consumer (PITR, CMEK) |
| `stack/bus.tf` | Avro schema of the event envelope, topic with schema settings, regional storage policy, retention and CMEK; per consumer: subscription, dead-letter topic and a subscription that holds its messages; the grants the Pub/Sub service agent needs for dead-lettering, push tokens and BigQuery writes |
| `stack/functions.tf` | Source bucket (CMEK, expiring), Artifact Registry repository, the `orders` function (IAM-only callers, Direct VPC egress) and the `billing` and `notifications` functions (internal ingress), Secret Manager secret for the SendGrid key (no value) |
| `stack/relay.tf` | Cloud Run job `relay` (Direct VPC egress, no retries, image ignored after the first apply) and the Cloud Scheduler job that runs it |
| `stack/analytics.tf` | BigQuery dataset and table `order_events` (CMEK, partitioned by `publish_time`, partition filter required, clustered by type and version) |
| `stack/iam.tf` | Nine service accounts (orders, relay, scheduler, per-consumer runtime and push identities, analytics writer, function builds) and their grants, each on one resource or conditioned to one |
| `stack/alerts.tf` | Optional e-mail channel; per consumer an alert on dead-letter backlog and one on lag (oldest unacked message); one on failed relay executions |
| `stack/kms.tf` | Key ring and key in the stack's region, 90-day rotation; encrypter/decrypter for the Pub/Sub, BigQuery, Cloud SQL, Firestore and Cloud Storage service agents |
| `stack/main.tf` | Required APIs (left enabled on destroy) |
| `src/orders/` | Function: validates `POST {customer_id, amount_cents, currency}` and inserts the order and its event in one transaction |
| `src/relay/` | Job: drains the outbox in batches, publishes with ordering keys, marks rows published; `Dockerfile` for `gcloud run jobs deploy --source` |
| `src/billing/`, `src/notifications/` | Push handlers, idempotent on the event `id` |
| `db/schema.sql` | Tables `orders` and `outbox`, the partial index the relay uses, and the grants of each database role |

## Choices

- **The event envelope.** Every event is
  `{id, type, version, source, occurred_at, key, data}`: `id` is the outbox `event_id` (a UUID chosen by the orders
  service), `type` is `order.created`, `version` is the version of `data` for that type, `key` is the order id.
  The relay also sets the Pub/Sub attributes `type` and `version` (subscription filters use them) and the
  ordering key. The Pub/Sub message id is *not* the identity of the event: a relay retry publishes the same event
  again with a new message id.
- **Dedup key: the envelope `id`.** Billing creates its charge document with the event id as document id; Firestore's
  `create()` fails if it exists, so the write is both the side effect and the dedup marker. Notifications creates a
  marker with the same id before sending and deletes it if sending fails, so a retry sends it; a crash between
  sending and replying can still send an e-mail twice, which is the usual trade-off for an external side effect
  without an idempotency key at the provider. Analytics stores every delivery; deduplicate in queries (see Deploy).
- **Schema on the topic, versioned two ways.** The Avro schema is attached to the topic with JSON encoding, so a
  message that does not match is rejected at publish time and stays in the outbox. Backward-compatible changes
  (a new field with a default) are new *revisions* of the same schema: changing `definition` commits one, and the
  topic accepts every revision. A breaking change is a new `version` of the event, published side by side with
  the old one until every consumer has moved; consumers ignore `(type, version)` pairs they do not know. The
  BigQuery subscription drops fields the table does not have yet (`drop_unknown_fields`).
- **Push to Cloud Run functions, not Eventarc.** An Eventarc trigger (or a function with `event_trigger`) creates
  and owns its own subscription, so dead-lettering, retry backoff, filters and ordering would be set out of band
  on a resource Terraform does not manage. A push subscription keeps all of that here. Pub/Sub authenticates with
  an OIDC token of a push identity that holds `run.invoker` on that one function only; the function's ingress is
  internal-only, which still admits Pub/Sub push from the same project.
- **One subscription, one DLQ, one identity per consumer.** A slow or broken consumer only grows its own backlog
  and fills its own dead-letter topic; the others keep going. Each consumer function has its own
  `max_instance_count`, each runtime identity reaches only its own Firestore database (an IAM condition on the
  database name), and the runtime identity is not the push identity. Dead-letter topics deliver nowhere by
  themselves, so each one has a `-dlq-hold` subscription that keeps messages for seven days.
- **Ordering per order, not global.** The relay publishes with `ordering_key = order id` and the push
  subscriptions enable message ordering, so events of one order arrive in outbox order and different orders are
  processed in parallel. Once a message is dead-lettered, later messages with the same key are delivered, so a
  consumer that cares must tolerate a gap. The BigQuery subscription does not need ordering.
- **Filter at the bus.** Billing and notifications subscribe with `attributes.type = "order.created"`: other
  event types never invoke (or bill) them. Analytics takes everything.
- **Cloud SQL, not a serverless store.** The outbox needs a transaction that covers the business row and the
  event row; Cloud SQL PostgreSQL gives that with the same SQL as on the other platforms. The serverless alternative
  on Google Cloud is Firestore or Spanner: write the order and the event in one Firestore transaction, or use a
  Spanner change stream with the Dataflow template to Pub/Sub instead of a relay. Cloud SQL does not scale to zero:
  in `dev` it is the main fixed cost.
- **The relay polls; CDC is the upgrade.** Cloud Scheduler cannot fire more often than once a minute. With
  `relay_poll_seconds = 0` (`dev`) one execution drains the outbox and exits: up to a minute of latency, a few
  seconds of job time. In `prod` (`50`) each execution keeps polling once a second for most of the minute: about a
  second of latency for roughly 50 vCPU-seconds per minute. `FOR UPDATE SKIP LOCKED` makes an overlapping
  execution harmless. When polling load or latency matters, replace the job with Debezium Server (Pub/Sub sink) on
  logical decoding (`cloudsql.logical_decoding` flag); producers and consumers do not change. That is the
  "CDC and versioned contracts" tier of the case; this stack is the first tier with that tier's dead-lettering,
  ordering keys and schemas already in place.
- **Orders as a Cloud Run function.** The diagram's orders service is any Cloud Run workload; a function lets
  Terraform deploy it from `src/` like the consumers, with Direct VPC egress to Cloud SQL and no connector to pay
  for. It accepts only callers in `orders_invokers` (identity token + `run.invoker`); there is no `allUsers`.
  In a real system this is your existing service: what matters is the transaction in `src/orders/main.py`.
- **The relay is a Cloud Run job with its own image.** Jobs run containers, so Terraform creates the job with a
  placeholder image and ignores later image changes; `gcloud run jobs deploy --source src/relay` builds and
  deploys the code.
- **No database passwords.** The orders function and the relay log in as their service accounts
  (`CLOUD_IAM_SERVICE_ACCOUNT` users, OAuth token as the password) through the Cloud SQL Python connector over the
  private IP. `db/schema.sql` gives `orders` only `INSERT` on both tables and the relay only `SELECT` on the
  outbox and `UPDATE (published_at)`. TLS is required; client certificates are not, because identity comes from IAM.
- **CMEK where it is cheap.** The topics (all of them, so dead-lettered data is covered too), Cloud SQL, the BigQuery
  dataset and table, the Firestore databases and the source bucket use the stack key; the cost is the key versions
  and KMS operations. Messages are stored only in the stack's region (`message_storage_policy`). Artifact Registry
  and Secret Manager stay on Google-managed keys: their CMEK needs service agents that only `gcloud beta` creates,
  and they hold code and one API key. Cloud Logging CMEK is a project or organisation setting.
- **SendGrid is optional.** Google Cloud has no first-party transactional e-mail. Set `email_sender` and add the API
  key as a version of the `email_secret` and the notifications function sends through the SendGrid HTTP API;
  otherwise it logs what it would send. Events carry ids, not personal data: `_recipient()` treats a
  `customer_id` containing `@` as the address only so the sample can be tried; replace it with a lookup.
- **Alerts.** Any message in a dead-letter queue (error), a consumer whose oldest unacked message is older than
  `lag_alert_seconds` (warning), and three failed relay executions in ten minutes (error: events are safe in the
  database but not flowing). Without `alert_email` the policies exist with no channel; attach your own.
- **Left out:** pruning published outbox rows (a scheduled `DELETE … WHERE published_at < now() - interval '7
  days'` by an admin role; the relay cannot delete), Debezium/CDC, exactly-once delivery (pull subscriptions only;
  idempotent consumers make it unnecessary), Pub/Sub snapshots before risky deploys, a load balancer and Cloud Armor
  in front of the orders function, a dashboard, and the CI identity (`architectures/iam-keyless-ci`).

## What drives the cost

Fixed: the Cloud SQL instance (doubled with high availability) and its storage, the KMS key versions. Variable:
relay job vCPU and memory seconds (small in `dev`, about 50 vCPU-seconds per minute in `prod`), Cloud Scheduler
(one job), Pub/Sub throughput per TiB published and delivered, retained-message storage (`topic_retention`, seven
days on each subscription), BigQuery subscription writes, BigQuery storage and the bytes your queries scan (the
partition filter keeps them small), function invocations and CPU, Firestore reads and writes, KMS operations.
With no traffic `dev` costs roughly the database plus a few minutes of job time per day.

## Deploy

Prerequisites: Terraform ≥ 1.11, a Google Cloud project with billing, `gcloud`, and an identity that can apply it
(your own or the CI identity from `architectures/iam-keyless-ci/gcp`) with permission to enable services, create
service accounts and project IAM bindings, KMS keys, Cloud SQL, Pub/Sub, BigQuery, Firestore, functions and jobs,
and `iam.serviceAccountUser` on the service accounts the stack creates.

The Cloud SQL, Firestore and Pub/Sub service agents must exist before the first apply, because the stack grants
them the key:

```bash
gcloud services enable sqladmin.googleapis.com firestore.googleapis.com pubsub.googleapis.com --project <project-id>
for s in sqladmin firestore pubsub; do
  gcloud beta services identity create --service=$s.googleapis.com --project <project-id>
done
```

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # gcp_project_id, db_admin_iam_users, orders_invokers
terraform init -backend-config=bucket=<state-bucket>
terraform plan -out tfplan
terraform apply tfplan
```

Create the tables and grants once, as one of `db_admin_iam_users`, from a host that can reach the private IP
(a VM in the stack's subnet, for example) with the Cloud SQL Auth Proxy:

```bash
cloud-sql-proxy --private-ip --auto-iam-authn "$(terraform output -raw db_instance_connection_name)" &
psql "host=127.0.0.1 dbname=orders user=dba@example.com sslmode=disable" \
  -v orders_user="$(terraform output -json db_iam_users | jq -r .orders)" \
  -v relay_user="$(terraform output -json db_iam_users | jq -r .relay)" \
  -f ../../db/schema.sql
```

Deploy the relay code (Cloud Build builds `src/relay/Dockerfile`), then create an order and follow it:

```bash
gcloud run jobs deploy "$(terraform output -raw relay_job)" --source ../../src/relay --region europe-west1

curl -s -X POST "$(terraform output -raw orders_url)" \
  -H "Authorization: Bearer $(gcloud auth print-identity-token)" -H 'content-type: application/json' \
  -d '{"customer_id":"c-1","amount_cents":1999,"currency":"EUR"}'

gcloud run jobs execute "$(terraform output -raw relay_job)" --region europe-west1 --wait   # or wait for the next tick
gcloud logging read 'resource.labels.service_name=~"-(billing|notifications)$" AND jsonPayload.event_id:*' --limit 10
```

Analytics, one row per event (deliveries are at-least-once):

```sql
SELECT * EXCEPT (n) FROM (
  SELECT *, ROW_NUMBER() OVER (PARTITION BY id ORDER BY publish_time) AS n
  FROM `<analytics_table>`
  WHERE publish_time >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 7 DAY)
) WHERE n = 1
```

Replay: messages that reached a dead-letter queue wait in `dead_letter_subscriptions`; pull them, fix the cause and
publish them again to the topic (consumers deduplicate on `id`). To reprocess everything since a point in time,
`gcloud pubsub subscriptions seek <subscription> --time=<RFC 3339>` within `topic_retention`.

`prod` differs only in sizes and protections: a regional (high-availability) database with 30 backups, a relay that
polls every second, up to 20 instances per function, 10 delivery attempts, seven days of topic retention,
analytics partitions kept forever, a tighter lag alert, and deletion protection on the database, the Firestore
databases, the relay job and the analytics table.

## Checks

```bash
../../../scripts/check.sh architectures/event-driven/gcp   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked Google provider: names (including the 30-character service
account limit), one subscription and dead-letter topic per consumer with a holding subscription and an alert,
ordering and push authentication, the Avro envelope on the topic and the BigQuery subscription, CMEK on topics,
database, analytics table and Firestore, regional message storage, the scope of every grant (topic, function,
Firestore database, Cloud SQL instance), private IAM-only database access, internal-only consumers, and input
validation are verified without a project.
