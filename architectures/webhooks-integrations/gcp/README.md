# Webhooks and resilient integrations on GCP

> **Scope.** This stack is the *minimum viable* option of the case: Cloud Run as the receiver, Firestore as the raw
> event inbox, one Pub/Sub topic with dead-lettering and a Cloud Run function as the processor, plus what every
> stack in this repository adds (a customer-managed key, alerts, one identity per component). The *balanced* option
> adds a Firestore trigger through Eventarc that publishes whatever was stored but never enqueued, one topic per
> provider, and Cloud Tasks for rate-limited outbound calls; *high volume* adds a global load balancer with Cloud
> Armor, Cloud Run in several regions, multi-region Firestore and an archive in Cloud Storage.

The receiver checks the Standard Webhooks signature with the provider's secret from Secret Manager, stores the
untouched body in Firestore under `<provider>:<webhook-id>`, publishes a reference to Pub/Sub and answers 2xx in
milliseconds. A push subscription delivers each reference to the processor function, which skips events already
processed, calls the third-party API with a timeout, retries with back-off and jitter and a circuit breaker, and
marks the event processed. What keeps failing ends up in a dead-letter topic with an alert.

```
provider ──HTTPS, webhook-id/-timestamp/-signature──▶ Cloud Run "receiver" (allUsers: the signature authenticates)
                                                        │ 1 · secret of the provider (cached 5 min) ◀── Secret Manager
                                                        │     "<name>-webhook-<provider>" (CMEK, receiver only)
                                                        │ 2 · HMAC over the raw bytes, timestamp within ±300 s
                                                        │ 3 · create() "<provider>:<id>" ──▶ Firestore "<name>-inbox"
                                                        │       exists → 200 duplicate        (CMEK, PITR, TTL on expires_at)
                                                        │ 4 · publish {provider, event_id} ──▶ topic "<name>-webhooks" (CMEK)
                                                        └ 5 · status enqueued, 202
                         subscription "<name>-processor" (push, OIDC of a push-only identity, back-off 10-600 s)
                                       │ ×max_delivery_attempts ──▶ topic "<name>-webhooks-dlq" ──▶ sub "-dlq-hold" (7 days)
                                       ▼                                                               └─▶ alert
                         function "processor" (internal ingress, 1 event per instance, max instances = pace)
                                       │ already processed → ack
                                       │ POST body to TARGET_URL: 5 s timeout, 3 attempts, full jitter, breaker
                                       └ status processed (transaction)
                         Cloud Monitoring: dead letters, processor lag, receiver 5xx
```

## What gets created

| File | Resources |
|---|---|
| `stack/main.tf` | Required APIs (left enabled on destroy), derived names |
| `stack/kms.tf` | Key ring and key in the stack's region, 90-day rotation; encrypter/decrypter for the Firestore, Pub/Sub, Secret Manager and Cloud Storage service agents |
| `stack/secrets.tf` | One Secret Manager secret per entry of `webhook_providers` (user-managed replica in the stack's region, CMEK) and its first version, generated ephemerally and written with `secret_data_wo` |
| `stack/data.tf` | Firestore Native database `inbox` (PITR, CMEK, delete protection per environment); TTL policy on `events.expires_at`; single-field indexes turned off for `expires_at` and `body` |
| `stack/receiver.tf` | Cloud Run service `receiver` (public ingress, `allUsers` invoker, instance cap, image ignored after the first apply) |
| `stack/queue.tf` | Topic `webhooks` and dead-letter topic (CMEK, regional storage), the processor push subscription (OIDC, dead-letter policy, retry back-off), the `-dlq-hold` subscription, and the grants the Pub/Sub service agent needs for dead-lettering and push tokens |
| `stack/processor.tf` | Source bucket (CMEK, expiring), Artifact Registry repository for the function image, the `processor` Cloud Run function (internal ingress, concurrency 1) |
| `stack/iam.tf` | Four service accounts (receiver, processor, push, build) and their grants, each on one resource or conditioned to one |
| `stack/alerts.tf` | Optional e-mail channel; alerts on any dead-lettered message, on processor lag and on receiver 5xx |
| `src/receiver/` | Flask app for Cloud Run: `POST /webhooks/{provider}`; `Dockerfile` for `gcloud run deploy --source` |
| `src/processor/` | Push handler: idempotent processing and the protected outbound call (standard library only) |

Who can do what:

| Identity | Role | Scope |
|---|---|---|
| `<name>-receiver` | Secret Manager Secret Accessor | each signing secret, one binding per secret |
| | Pub/Sub Publisher | topic `webhooks` |
| | Cloud Datastore User | the `inbox` database (IAM condition) |
| `<name>-processor` | Cloud Datastore User | the `inbox` database (IAM condition); no secret, no topic |
| `<name>-proc-push` | Cloud Run Invoker | the processor function |
| `<name>-build` | Logs Writer, Storage Object Viewer, Artifact Registry Writer | project logs, the source bucket, the function repository |
| Pub/Sub service agent | Publisher; Subscriber; Service Account Token Creator | the DLQ topic; the processor subscription; the push identity |

## Choices

- **Standard Webhooks signatures.** The receiver expects `webhook-id`, `webhook-timestamp` (Unix seconds) and
  `webhook-signature` (`v1,<base64 HMAC-SHA256>`, space-separated when there are several) over
  `<id>.<timestamp>.<raw body>`. It reads the body as bytes before anything parses it, compares with
  `hmac.compare_digest`, and rejects timestamps more than `signature_tolerance_seconds` (300) away from its clock even
  with a valid signature: that is what stops replays. A secret starting with `whsec_` is base64-decoded, as the spec
  says. Providers with their own scheme (Stripe's `t=…,v1=…`, GitHub's `X-Hub-Signature-256`) need a small adapter
  in `_valid()`; the rest of the flow does not change.
- **Secrets only at runtime, rotation without rejections.** Each provider has its own secret. Terraform creates it with
  a random first value through an ephemeral resource and `secret_data_wo`, so it is in neither the plan nor the state;
  usually you then add the provider's value as a new version with `gcloud`. The receiver reads `latest` with its own
  identity and caches it for five minutes; on a failed check it reads it again (at most every 30 s), so a rotation
  is picked up immediately. A version may hold several secrets separated by spaces (`"new old"`): the receiver
  accepts either, so during a rotation nothing signed with the previous secret is rejected. Remove the old one when
  the provider has switched. The processor cannot read any secret.
- **Inbox first, then the queue.** The event is stored with `create()` on `<provider>:<url-encoded webhook-id>`, which
  fails if the document exists: that is the duplicate check, with no read before the write. Only then is the
  reference `{provider, event_id}` published, and the answer is `202 accepted`. Store and publish are two writes
  without a shared transaction. If publishing fails the receiver answers 500, the provider retries, the document
  already exists with status `received`, and the receiver publishes it then (`200 duplicate`). An event whose
  provider never retries stays `received` and has to be replayed by hand (see Deploy); the balanced option closes
  that gap with a Firestore trigger. The status update after publishing has a precondition on the document's update
  time, so it never overwrites `processed` written by a fast processor.
- **Messages carry references, not bodies.** The body (up to 256 KiB, larger requests get 413) stays in Firestore as
  bytes, not indexed; Pub/Sub carries 100 bytes. Logs carry provider and event id only, never bodies: the body is
  already in the inbox and log ingestion costs more than storage.
- **The processor is idempotent on `(provider, event_id)`.** It skips events already `processed`, sends the
  `idempotency-key: <provider>:<event_id>` header so the third party can drop our own retries, and marks the event
  `processed` in a transaction after the call. A crash between the call and the mark repeats the call on
  redelivery; the idempotency key is what makes that harmless on the other side. Change `_call_target()` for your
  real effect (a business write in the same transaction as the marker, for example).
- **Outbound calls that do not drag you down.** Standard library only: a `TARGET_TIMEOUT_SECONDS` (5 s) timeout, up to
  `TARGET_MAX_ATTEMPTS` (3) attempts with exponential back-off and full jitter (0.5 s base, 8 s cap, `Retry-After`
  honoured up to the cap), retries only on network errors, 408, 429 and 5xx. Other 4xx are permanent: the event is
  not retried in-process. A circuit breaker opens after five consecutive failed events and fails fast for 60 s, then
  lets one call through. Failures answer non-2xx, so Pub/Sub redelivers with its own back-off (10 s to 10 min); after
  `max_delivery_attempts` the message goes to the dead-letter topic. The breaker lives in each instance's memory:
  with `processor_max_instances` instances there are that many breakers, which is enough to stop hammering a
  provider that is down; a shared breaker needs a shared store (Memorystore, or Firestore with a short TTL).
- **Rate limit by instance count.** The processor handles one event per instance (`max_instance_request_concurrency
  = 1`), so `processor_max_instances` is the most concurrent calls the third party ever sees. Per-second quotas are
  the balanced option's job: Cloud Tasks queues have `max_dispatches_per_second` per destination.
- **Push to a Cloud Run function, not Eventarc.** A function with `event_trigger` gets a subscription that Eventarc
  owns, so its dead-letter policy and retry back-off would be set out of band. A push subscription keeps them here.
  Pub/Sub authenticates with an OIDC token of a push identity that holds `run.invoker` on the processor only, and the
  function's ingress is internal, which still admits Pub/Sub push from the same project.
- **The receiver is a Cloud Run service with its own image.** Like the relay in `event-driven/gcp`, Terraform
  creates it with a placeholder image and ignores later image changes; `gcloud run deploy --source src/receiver`
  builds and deploys the code. It is public (`allUsers`) because providers cannot present a Google identity: the
  signature is the authentication. Organisations with `iam.allowedPolicyMemberDomains` block `allUsers`; set
  `invoker_iam_disabled = true` on the service instead. Max instances × concurrency is the fuse: beyond it Cloud Run
  answers 429 and providers retry later. `prod` keeps one instance warm so the first webhook of a burst does not
  pay a cold start.
- **CMEK where the data is.** The signing secrets, the inbox database, both topics (so dead-lettered data is covered
  too) and the source bucket use the stack key; messages are stored only in the stack's region. Artifact Registry
  stays on Google-managed keys (its CMEK needs a service agent only `gcloud beta` creates, and it holds code), and
  Cloud Logging CMEK is a project or organisation setting.
- **Retention.** The receiver sets `expires_at = received_at + inbox_retention_days` (7 in `dev`, 30 in `prod`) and the
  Firestore TTL policy deletes old events with no code of ours (usually within a day of expiry). PITR keeps seven
  days of history on top. The topic keeps messages for `topic_retention` so the subscription can seek back.
- **Left out:** the inbox-to-queue relay (balanced option), one topic per provider, Cloud Tasks for per-second quotas,
  Cloud Armor and a load balancer in front of the receiver (an extension; also needed for a provider IP allowlist),
  an archive in Cloud Storage, a fixed outbound IP (Direct VPC egress + Cloud NAT), Data Access audit logs for
  Secret Manager (a project-wide audit config; turn it on to audit every read of the signing secrets), and the CI
  identity (`architectures/iam-keyless-ci`).

## What drives the cost

Variable only, with no traffic close to nothing: receiver and processor requests and vCPU/GiB-seconds (`prod` keeps
one receiver instance warm, which is the only always-on cost), Cloud Build minutes when the processor changes,
Firestore writes (three per event: create, enqueued, processed), reads and storage, Pub/Sub throughput and retained
messages, Secret Manager access operations (a few per instance every five minutes thanks to the cache), KMS key
versions and operations, and log ingestion.

## Deploy

Prerequisites: Terraform ≥ 1.11, a Google Cloud project with billing, `gcloud`, and an identity that can apply it
(your own or the CI identity from `architectures/iam-keyless-ci/gcp`) with permission to enable services, create
service accounts and project IAM bindings, KMS keys, secrets, Firestore databases, Pub/Sub, Cloud Run services and
functions, and `iam.serviceAccountUser` on the service accounts the stack creates.

The Firestore, Pub/Sub and Secret Manager service agents must exist before the first apply, because the stack grants
them the key:

```bash
gcloud services enable firestore.googleapis.com pubsub.googleapis.com secretmanager.googleapis.com --project <project-id>
for s in firestore pubsub secretmanager; do
  gcloud beta services identity create --service=$s.googleapis.com --project <project-id>
done
```

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # gcp_project_id, webhook_providers, target_url, alert_email
terraform init -backend-config=bucket=<state-bucket>
terraform plan -out tfplan
terraform apply tfplan

# deploy the receiver code (Cloud Build builds src/receiver/Dockerfile), keeping its identity
gcloud run deploy "$(terraform output -raw receiver_service)" --source ../../src/receiver --region europe-west1 \
  --service-account "$(terraform output -raw receiver_service_account)"

# set the provider's secret (here a new one you would give to the provider), never on the command line of a shared host
SECRET=$(terraform output -json signing_secrets | jq -r .example)
RAW=$(openssl rand -base64 24)
printf 'whsec_%s' "$RAW" | gcloud secrets versions add "$SECRET" --data-file=-
```

Send a signed test event (the same command works against every platform of this case):

```bash
KEY=$(printf '%s' "$RAW" | base64 -d | xxd -p -c 256)
ID="evt_$(date +%s)"; TS=$(date +%s); BODY='{"type":"payment.succeeded","amount":1999}'
SIG=$(printf '%s' "$ID.$TS.$BODY" | openssl dgst -sha256 -mac HMAC -macopt hexkey:$KEY -binary | base64)
curl -s -X POST "$(terraform output -raw webhook_url)/example" -H 'content-type: application/json' \
  -H "webhook-id: $ID" -H "webhook-timestamp: $TS" -H "webhook-signature: v1,$SIG" -d "$BODY"   # 202 accepted
# the same request again → 200 duplicate; a changed body → 401; a timestamp 10 minutes old → 401
gcloud logging read "jsonPayload.event_id=\"$ID\"" --limit 10
```

Rotation: add a version `"<new> <old>"`, switch the provider to the new secret, then add a version with `<new>` only.

Replay: dead-lettered references wait in `dead_letter_subscription` (the raw events are still in the inbox). Fix the
cause, then republish them; the processor skips what is already processed:

```bash
DLQ=$(terraform output -raw dead_letter_subscription); TOPIC=$(terraform output -raw topic)
while m=$(gcloud pubsub subscriptions pull "$DLQ" --limit 1 --format=json) && [ "$m" != "[]" ]; do
  gcloud pubsub topics publish "$TOPIC" --message "$(echo "$m" | jq -r '.[0].message.data' | base64 -d)"
  gcloud pubsub subscriptions ack "$DLQ" --ack-ids "$(echo "$m" | jq -r '.[0].ackId')"
done
```

Events stored but never enqueued (status `received` for more than a few minutes) are republished the same way with
`{"provider": …, "event_id": …}` built from the inbox document; to reprocess everything since a point in time,
`gcloud pubsub subscriptions seek <subscription> --time=<RFC 3339>` within `topic_retention`.

`prod` differs only in sizes and protections: a warm receiver instance and up to 20, up to 10 processor instances,
10 delivery attempts, 30 days in the inbox, seven days of topic retention, a tighter lag alert, and deletion
protection on the inbox database and the receiver service.

## Checks

```bash
../../../scripts/check.sh architectures/webhooks-integrations/gcp   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with mocked Google and random providers: names (including the 30-character service
account limit), one signing secret per provider, the dead-letter policy, its attempts, holding subscription and
alert, the push identity and internal-only processor with one event per instance, the receiver as the only reader of
the signing secrets (one binding per secret, nothing for the processor) and as publisher on the topic only, the
inbox grant conditioned on its database, CMEK on topics, inbox, bucket and secrets, regional message storage, the TTL
policy, the receiver's limits and public entry point, production protections and input validation are verified
without a project. Both Python files compile (`python3 -m py_compile`); the code was not run against Google Cloud.
