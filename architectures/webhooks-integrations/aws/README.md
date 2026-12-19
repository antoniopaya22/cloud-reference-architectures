# Webhooks and resilient integrations on AWS

> **Scope.** This stack is the *minimum viable* option of the case: an HTTP API with a receiver Lambda, an
> on-demand DynamoDB inbox, a standard SQS queue with its DLQ and a processor Lambda. The *balanced* option adds
> DynamoDB Streams with EventBridge Pipes into SQS (a relay that closes the inbox-to-queue gap without relying on
> the provider's retries), one queue per provider with its own maximum concurrency, and alarms per queue.

The receiver verifies the provider's HMAC signature and timestamp, stores the raw event in DynamoDB with a
conditional write and sends a reference to SQS, all in milliseconds and with no business logic. The processor
reads the event from the inbox, applies it once (here: forwards it to a third-party API with timeouts, retries
with back-off and jitter, and a circuit breaker) and marks it processed. Whatever keeps failing ends in the DLQ,
which raises an alarm. One customer-managed KMS key encrypts everything.

```
provider ──HTTPS POST /webhooks/<provider>──▶ API Gateway HTTP API (one route per provider, throttling, access logs)
  webhook-id · webhook-timestamp · webhook-signature              │
                                                                  ▼
                 Secrets Manager ◀── GetSecretValue ── Lambda "receiver" ── 401 bad signature / stale timestamp
                 <name>/webhooks/<provider> (KMS)        │ 1 · PutItem attribute_not_exists(pk) ──▶ DynamoDB "inbox"
                                                         │     (exists → 200 duplicate)            pk = <provider>#<id>
                                                         │ 2 · SendMessage {provider, event_id}    raw body · status · TTL
                                                         ▼ 3 · status = enqueued → 202                      ▲
                       SQS "events" (KMS) ──×max_receive_count──▶ SQS "events-dlq" (14 days)                │
                              │ batch 10, ReportBatchItemFailures,         │ alarm at the first message     │
                              ▼ maximum concurrency                        ▼                                │
                       Lambda "processor" ── GetItem / status = processed ─┼────────────────────────────────┘
                              │ timeout · 3 attempts · back-off + jitter · circuit breaker
                              ▼                                    CloudWatch alarms (DLQ, queue age, 5xx) ─▶ SNS (KMS)
                       third-party API (target_url, idempotency-key header)
```

## What gets created

| File | Resources |
|---|---|
| `stack/api.tf` | HTTP API, one `POST /webhooks/<provider>` route per provider (no authorizer: see Choices), `$default` stage with throttling and JSON access logs (identifiers only), invoke permission for those routes |
| `stack/secrets.tf` | One Secrets Manager secret per provider (KMS), with an initial random value written with `secret_string_wo` from an ephemeral password |
| `stack/data.tf` | DynamoDB inbox: on-demand, key `pk`, TTL on `expires_at`, point-in-time recovery, encrypted with the stack key, deletion protection in prod |
| `stack/queue.tf` | SQS queue and DLQ (KMS, TLS only), redrive after `max_receive_count`, redrive-allow policy limited to the queue |
| `stack/functions.tf` | The `receiver` and `processor` functions packaged from `src/` (arm64, X-Ray, JSON logs in KMS log groups, concurrency caps) and the SQS event source mapping (batching, partial batch failures, maximum concurrency) |
| `stack/iam.tf` | One role per function, limited to this stack's resources (see Choices) |
| `stack/alarms.tf` | SNS alarm topic (KMS, optional e-mail), an alarm at the first DLQ message, one when the oldest queued event gets too old, one on 5xx answers from the API |
| `stack/kms.tf` | Stack key with yearly rotation, usable by CloudWatch Logs (this stack's log groups) and CloudWatch alarms |
| `src/` | `receiver.py` (signature, inbox, enqueue), `processor.py` (idempotent apply, partial batch failures) and `outbound.py` (timeouts, retries, circuit breaker). Only `boto3` and the standard library, nothing to vendor |

## Choices

- **Signature: [Standard Webhooks](https://www.standardwebhooks.com).** The provider sends `webhook-id`,
  `webhook-timestamp` and `webhook-signature: v1,<base64 HMAC-SHA256>` over `"<id>.<timestamp>.<body>"`.
  - The HMAC is computed over the bytes the provider sent: when API Gateway hands the body base64-encoded
    (`isBase64Encoded`), the receiver decodes it first; it never re-serialises JSON.
  - Signatures are compared with `hmac.compare_digest`.
  - A timestamp more than `signature_tolerance_seconds` (300) away from now is rejected even with a good
    signature: that is what stops replays.
  - Providers with their own scheme (Stripe's `t=…,v1=…`, GitHub's `sha256=…`) need a few lines changed in
    `verify()`; the rest of the flow stays the same.
- **One signing secret per provider, rotation without downtime.** Each secret's value may hold several secrets
  separated by spaces; the receiver accepts a signature made with any of them. To rotate: put `new old` in the
  value, switch the provider to the new secret, then leave only `new`. The receiver caches secrets for 5
  minutes. Terraform writes an initial random value with a write-only argument, so no secret reaches the state.
  Replace it with the provider-issued secret (see Deploy); Terraform only writes again if you bump
  `signing_secret_version`. No rotation Lambda: the secret lives on the provider's side too.
- **Routes without an authorizer, on purpose.** Providers cannot obtain a JWT or sign with SigV4, so the HMAC
  signature is the authentication. There is one route per provider, so an unknown provider gets a 404 from API
  Gateway without invoking the function. Stage throttling and the receiver's reserved concurrency bound
  what a flood can cost. HTTP API does not support AWS WAF: for IP allowlists or WAF rules use a REST API or put
  CloudFront in front (the "WAF and provider IP allowlist" extension).
- **The inbox is the first line against duplicates.** `PutItem` with `attribute_not_exists(pk)` (pk =
  `<provider>#<webhook-id>`) stores the raw body as a binary attribute. A redelivery fails the condition, gets
  the stored item back (`ReturnValuesOnConditionCheckFailure`) and answers 200 without enqueuing again. TTL
  removes events after `inbox_retention_days` without consuming write capacity. Keep that retention above the
  DLQ's 14 days, so a replayed message still finds its event.
- **The inbox-to-queue gap.** Storing and enqueuing are two writes without a shared transaction. If the
  `SendMessage` fails, the receiver answers 500 and the event stays `received`. The provider retries, and the
  retry finds the item still `received` and enqueues it then. A provider that never retries leaves the event
  `received`: find those events with
  `aws dynamodb scan --table-name <inbox> --filter-expression '#s = :r' --expression-attribute-names '{"#s":"status"}' --expression-attribute-values '{":r":{"S":"received"}}'`
  and send their references to the queue. The balanced option replaces this with DynamoDB Streams and
  EventBridge Pipes.
- **Messages are references.** SQS carries `{"provider", "event_id"}`, never the payload, so the 256 KB message
  limit never applies and the body exists in one place. The receiver refuses bodies over 256 KB (413).
- **Idempotent processor.** It reads the item with a consistent read, skips it if it is already `processed`,
  applies the effect and then marks it `processed` with a conditional update. If it crashes between the effect
  and the mark, the message is processed again, so the outbound call carries
  `idempotency-key: <provider>:<webhook-id>` for the third party to deduplicate. When the effect is a write
  of your own, do it and the mark in one `TransactWriteItems`. Standard queue, not FIFO: FIFO deduplicates
  for only five minutes and the processor has to be idempotent anyway.
- **Outbound calls that do not drag you down** (`src/outbound.py`, standard library only):
  - a 5 s timeout per attempt;
  - up to 3 attempts per delivery, with exponential back-off and full jitter (0.5 s base, 8 s cap), honouring
    `Retry-After`;
  - only connection errors, timeouts, 408, 429 and 5xx are retried. Any other 4xx is a permanent error.
  - after 5 failed events in a row, a circuit breaker fails fast for 60 s, then lets one trial call through.
    The breaker is per warm instance, which is enough to stop hammering a third party that is down. A breaker
    shared across instances needs shared state (a DynamoDB item, or Redis in the balanced option).

  A failed message goes back to the queue after the visibility timeout (12 minutes): that is the outer,
  slow retry.
- **Partial batch failures and a pace.** The event source mapping delivers batches of up to 10 (with a 5 s
  window, which cuts invocations), and `ReportBatchItemFailures` retries only the failed messages. Its
  `maximum_concurrency` is the rate limit towards the third party, and the function's reserved concurrency
  matches it, so Lambda never throttles messages back into the queue.
- **DLQ, alarm and replay.** After `max_receive_count` deliveries (5 in prod, 3 in dev) a message moves to the DLQ
  (kept 14 days) and the alarm fires at the first one. Fix the cause, then redrive (see Deploy): the processor
  skips whatever was already applied.
- **No VPC.** The functions only call AWS APIs and the third party over HTTPS. If the third party only accepts
  registered IPs, put the processor in private subnets with a NAT Gateway and an Elastic IP (the "Fixed outbound
  IP" extension) and add VPC endpoints for DynamoDB and SQS. Without that requirement, a NAT Gateway is only cost.
- **Least privilege per function.**
  - `receiver`: `GetSecretValue` on the signing secrets only, `PutItem`/`UpdateItem` on the inbox,
    `SendMessage` on the queue.
  - `processor`: consume the queue, `GetItem`/`UpdateItem` on the inbox, and no secret at all.
  - Neither can delete or scan the inbox. KMS use is scoped with `kms:ViaService`.
  - Both roles carry `permissions_boundary_arn` when given.
- **Logs carry identifiers, never bodies.** The access log records route, status and latency; the functions log
  provider, event ID and outcome. The body is already in the inbox, and log ingestion costs more than storage.
- **Left out:** the balanced and high-volume pieces (relay, per-provider queues, WAF, multi-Region), an archive in
  S3 beyond the inbox TTL, a fixed outbound IP, and the CI identity (`architectures/iam-keyless-ci`). Lambda
  reserved concurrency needs an account limit above the default 10 for new accounts (`dev` reserves 7).

## What drives the cost

Fixed: the KMS key and one Secrets Manager secret per provider.

Variable:
- API Gateway requests;
- Lambda duration × memory, on arm64 (the processor waits on the third party, so its timeout matters);
- DynamoDB writes: about three per event (put, enqueued, processed) plus one read;
- SQS requests, kept low by long polling and 5-second batching;
- Secrets Manager API calls, few thanks to the 5-minute cache;
- log ingestion.

With no traffic the stack costs little more than the key and the secrets.

## Deploy

Prerequisites: Terraform ≥ 1.11, an AWS account, and either your own credentials or the CI role created by
`architectures/iam-keyless-ci/aws`.

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # set aws_account_id, webhook_providers, optionally target_url and alarm_email
terraform init -backend-config=bucket=<state-bucket>
terraform plan -out tfplan
terraform apply tfplan

# put the provider-issued signing secret in place of the random one (during a rotation: "new old")
SECRET_ARN=$(terraform output -json signing_secret_arns | jq -r .example)
aws secretsmanager put-secret-value --secret-id "$SECRET_ARN" --secret-string '<provider-issued secret>'

# send a signed test event the way a provider would
URL=$(terraform output -json webhook_urls | jq -r .example)
SECRET=$(aws secretsmanager get-secret-value --secret-id "$SECRET_ARN" --query SecretString --output text | cut -d' ' -f1)
ID="evt_$(date +%s)"; TS=$(date +%s); BODY='{"type":"payment.succeeded","amount":1999}'
KEY_HEX=$(case "$SECRET" in whsec_*) printf '%s' "${SECRET#whsec_}" | base64 -d ;; *) printf '%s' "$SECRET" ;; esac | xxd -p -c 256)
SIG=$(printf '%s' "$ID.$TS.$BODY" | openssl dgst -sha256 -mac HMAC -macopt hexkey:"$KEY_HEX" -binary | base64)
curl -s -X POST "$URL" -H 'content-type: application/json' \
  -H "webhook-id: $ID" -H "webhook-timestamp: $TS" -H "webhook-signature: v1,$SIG" -d "$BODY"   # 202 accepted
# the same request again → 200 duplicate; a tampered body or an old timestamp → 401

# after fixing whatever filled the DLQ: move its messages back to the queue
aws sqs start-message-move-task --source-arn "$(terraform output -raw dlq_arn)" \
  --destination-arn "$(terraform output -raw queue_arn)"
```

A secret with the `whsec_` prefix is base64-decoded after the prefix, as in the Standard Webhooks specification;
any other secret (such as the random initial one) is used as plain UTF-8 bytes.

`prod` differs only in sizes and protections:
- more memory and concurrency for the receiver, and higher throttling limits;
- a higher processor concurrency (keep it within the third party's rate limit);
- 5 deliveries before the DLQ instead of 3;
- 30-day inbox and 365-day logs;
- deletion protection on the inbox table;
- a 30-day recovery window on deleted signing secrets.

## Checks

```bash
../../../scripts/check.sh architectures/webhooks-integrations/aws   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with mocked AWS and random providers. Without an account, it verifies:
- names;
- one route and one signing secret per provider;
- the redrive to the DLQ after `max_receive_count`, the redrive-allow policy, the visibility timeout and the DLQ
  alarm;
- partial batch failures and matching concurrency caps;
- inbox TTL, on-demand billing and PITR;
- the stack key on secrets, inbox, queues, topic and logs;
- the receiver reading exactly the configured signing secrets, the processor reading none, only the receiver
  sending to the queue, and neither deleting from the inbox;
- prod and dev protections;
- the permissions boundary on every role;
- input validation.

The Python code is checked with `python3 -m py_compile`; it has not been run against AWS by this repository.
