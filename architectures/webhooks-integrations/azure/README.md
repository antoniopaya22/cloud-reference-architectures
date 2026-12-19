# Webhooks and resilient integrations on Azure

> **Scope.** This stack is the *minimum viable* option of the case: Azure Functions on Flex Consumption,
> serverless Cosmos DB as the inbox and one Service Bus Standard queue with its dead-letter subqueue. There is no
> relay between inbox and queue and no per-provider throttling beyond the processor's instance cap. The
> *balanced* option adds a function on the Cosmos DB change feed that enqueues whatever the receiver stored but
> never sent, one queue per provider, `maxConcurrentCalls` tuned per destination and Azure Managed Redis for
> outbound rate limits.

An HTTP-triggered function verifies each webhook's signature with the provider's secret from Key Vault, stores
the raw event in Cosmos DB and sends a reference to a Service Bus queue, all before answering 202. A second
function, triggered by the queue, skips events already processed, forwards the event to the third-party API with
a timeout, retries with back-off and jitter and a circuit breaker, and marks it processed. What keeps failing
lands in the dead-letter subqueue and raises an alert. No component holds a key or a connection string: each
function has its own managed identity, and the receiver's can read the signing secrets and nothing else in the
vault.

```
provider ──HTTPS, webhook-id/-timestamp/-signature──▶ Function App "receiver" (Flex Consumption, public)
                                                        │ 1 · secret "webhook-<provider>" (Key Vault, role on that secret only)
                                                        │ 2 · HMAC-SHA256 over the raw bytes, ±300 s window, constant-time compare
                                                        │ 3 · create item id=<event id>, pk=<provider>  ──▶ Cosmos DB "inbox" (serverless, TTL, CMK)
                                                        │     409 → duplicate: 200 (re-enqueue only if never enqueued)
                                                        │ 4 · send {"provider","event_id"}, MessageId = provider:event_id
                                                        ▼ 5 · status "enqueued", 202
                              Service Bus Standard queue "webhooks" (duplicate detection, Entra only)
                                    │ peek-lock                          └─ after N deliveries ─▶ $DeadLetterQueue ──▶ alert ──▶ action group
                                    ▼
                    Function App "processor" (Service Bus trigger, no inbound, capped instances)
                        read item → processed? skip → POST body to TARGET_URL (timeout, retries + jitter, breaker,
                        idempotency-key) → status "processed"
```

## What gets created

| File | Resources |
|---|---|
| `stack/main.tf` | Resource group, derived names, optional `CanNotDelete` locks on the Cosmos DB account and the Service Bus namespace |
| `stack/keyvault.tf` | Premium Key Vault (RBAC, purge protection), HSM key with yearly rotation and the encryption identity Cosmos DB and Storage use; one signing secret per provider written with `value_wo`; optional Secrets Officer role for the deployer |
| `stack/data.tf` | Cosmos DB account (serverless, local auth disabled, continuous backup, CMK), `webhooks` database, `inbox` container (partition key `/provider`, TTL, index on `status` only) |
| `stack/bus.tf` | Service Bus Standard namespace (local auth disabled, TLS 1.2) and the `webhooks` queue: max delivery count, lock duration, TTL with dead-lettering on expiry, duplicate detection |
| `stack/functions.tf` | Per app (`receiver`, `processor`): storage account (no shared keys, CMK, infrastructure encryption), package container, Flex Consumption plan and Function App (Python 3.13) |
| `stack/identity.tf` | One identity per app and every role assignment: Key Vault Secrets User on each signing secret (receiver), Data Sender / Data Receiver on the queue, custom Cosmos DB data roles on the inbox container, host storage, telemetry |
| `stack/monitoring.tf` | Log Analytics, workspace-based Application Insights (Entra ID ingestion only), diagnostic settings (Cosmos DB, Key Vault audit, Service Bus, functions, blobs), action group, alerts on dead-lettered messages and on a backlog that does not drain |
| `src/receiver/` | `POST /webhooks/{provider}` (Python v2 model): signature check, inbox write, enqueue |
| `src/processor/` | Service Bus trigger: idempotency check, outbound call with timeout, retries, back-off with jitter and circuit breaker, status update |

Who can do what:

| Identity | Role | Scope |
|---|---|---|
| `<name>-receiver` | Key Vault Secrets User | each `webhook-<provider>` secret (not the vault) |
| | Azure Service Bus Data Sender | the `webhooks` queue |
| | Cosmos DB custom role: `readMetadata`, items `create`, `read`, `replace` | the `inbox` container |
| `<name>-processor` | Azure Service Bus Data Receiver | the `webhooks` queue |
| | Cosmos DB custom role: `readMetadata`, items `read`, `replace` | the `inbox` container |
| both | Storage Blob Data Owner (Functions host and package) | its own storage account |
| | Monitoring Metrics Publisher | Application Insights |
| `<name>-cmk` | Key Vault Crypto Service Encryption User | the stack key |

## Choices

- **The signature.** The receiver follows [Standard Webhooks](https://www.standardwebhooks.com): headers
  `webhook-id`, `webhook-timestamp` and `webhook-signature` (`v1,<base64>` entries separated by spaces), HMAC-SHA256
  over `<id>.<timestamp>.<raw body>`. The body is read with `req.get_body()` before anything parses it, and the
  comparison is `hmac.compare_digest`. A timestamp more than `signature_tolerance_seconds` (300) away from now is
  rejected even with a valid signature: that is what stops replays. Unknown provider → 404, bad or missing
  signature or stale timestamp → 401, body over 256 KiB → 413. If a provider signs differently (Stripe's
  `t=…,v1=…`, GitHub's `X-Hub-Signature-256`), adapt `_verified()`; the rest does not change.
- **Rotation without dropped events.** Each provider's Key Vault secret may hold several secrets separated by
  spaces; the receiver accepts a signature made with any of them and caches them for five minutes. Rotate by
  writing `"<new> <old>"`, switching the provider to the new secret, then writing `"<new>"`. Terraform only sets
  a random initial value (ephemeral, `value_wo`, never in the state); providers usually issue their own secret,
  which you write with `az keyvault secret set` (see Deploy). Key Vault audit logs record every read.
- **Inbox first, then the queue, then 202.** The item ID is the provider's event ID (URL-encoded: Cosmos DB IDs
  cannot contain `/ \ ? #`) and the partition key is the provider, so `(provider, event_id)` is unique and a
  redelivery's `create_item` fails with 409. The raw body is kept base64-encoded (Cosmos DB stores JSON only), with
  its content type. Status goes `received` → `enqueued` → `processed`; the container TTL (`inbox_retention_days`)
  deletes old events with no job.
- **The gap between inbox and queue.** Storing and sending are two writes without a shared transaction. If the
  send fails the receiver answers 500, the provider retries, and the retry finds the item still `received` and
  enqueues it. That closes the gap for every provider that retries. An event whose provider never retries stays
  `received`: query `SELECT * FROM c WHERE c.status = 'received'` and replay it, or add the change-feed relay of
  the balanced option.
- **Duplicates.** The inbox drops redeliveries from the provider; the queue's duplicate detection
  (`MessageId = <provider>:<event_id>`, 10 minutes) drops a second enqueue; the processor still checks the
  status before doing anything and updates it with an ETag condition. A crash between the outbound call and the
  status update means the third party sees the event twice, which is why every call carries
  `idempotency-key: <provider>:<event_id>`.
- **Outbound calls.** Standard library only: a `TARGET_TIMEOUT_SECONDS` (5) timeout, `TARGET_MAX_ATTEMPTS` (3)
  attempts with exponential back-off and full jitter (0.5 s base, 8 s cap, `Retry-After` honoured), retries only
  on network errors, 408, 429 and 5xx. Any other 4xx is permanent and goes straight to failure. After five failed
  events in a row the circuit breaker opens for 60 s and calls fail fast; then one trial call decides. The
  breaker lives in each instance's memory, so with several instances each one learns on its own; a shared breaker
  (Azure Managed Redis) belongs to the balanced option.
- **Retries and dead letters.** A failed run abandons the message, Service Bus redelivers it, and after
  `max_delivery_count` (5 in dev, 10 in prod) it moves to `webhooks/$DeadLetterQueue`, which raises a severity-2
  alert. Abandoned messages come back immediately, so while the third party is down for longer than a few runs
  messages reach the dead-letter subqueue quickly: that is intended, the replay after the outage is one command
  (see Deploy). Expired messages (`message_ttl`) are dead-lettered too, never dropped.
- **Rate limit towards the third party.** `processor_max_instances` × `maxConcurrentCalls` in
  `src/processor/host.json` (4) is the most calls in flight: 4 in dev, 20 in prod. Per-provider limits need one
  queue per provider, which the balanced option adds.
- **The receiver is public, the processor is not.** The webhook endpoint has no App Service authentication:
  providers cannot get Entra ID tokens, and the signature is the authentication. `receiver_max_instances` ×
  `receiver_http_concurrency` caps concurrent requests. The processor has only a Service Bus trigger and denies
  all inbound requests; its deployment endpoint stays reachable with Entra ID (basic auth off).
- **Customer-managed key where it is cheap.** The inbox and both storage accounts use the stack key through their
  own identity. Service Bus Standard (CMK is Premium-only; messages carry references, never bodies) and Log
  Analytics (CMK needs a dedicated cluster) stay on Microsoft-managed keys.
- **No VNet.** Flex Consumption without VNet integration has no fixed egress addresses, so the Key Vault,
  Cosmos DB and Storage firewalls stay open and only Entra ID principals with a role get in. With Service Bus
  Premium, add VNet integration to both apps, private endpoints for Key Vault, Cosmos DB, Storage and Service Bus,
  and close their public access. VNet integration plus a NAT Gateway is also the answer when a third party only
  accepts calls from registered IPs.
- **Not expressible in Terraform here.** The function code is published separately (Functions Core Tools or CI)
  so the platform builds the Python dependencies; `maxConcurrentCalls` lives in `host.json`, not in the stack.
- **Left out:** Front Door with WAF and provider IP allow lists, the change-feed relay, one queue per provider,
  an archive in Blob Storage, the CI identity (`architectures/iam-keyless-ci`).

## What drives the cost

Fixed: the Service Bus Standard base fee (around ten US dollars a month including the first 13 million
operations) and the Premium Key Vault HSM key. Variable: function execution time × instance memory, Cosmos DB
request units and storage (one write and one or two point reads and replaces per event), Key Vault operations
(one secret read per provider and instance every five minutes), Service Bus operations beyond the included ones,
Log Analytics ingestion. With no webhooks the stack costs the namespace base, the key and a few cents of storage.

## Deploy

Prerequisites: Terraform ≥ 1.11, the Azure CLI, Azure Functions Core Tools v4, the `Microsoft.Web`,
`Microsoft.DocumentDB` and `Microsoft.ServiceBus` resource providers registered, and an identity that can apply it
(your own, or the CI identity from `architectures/iam-keyless-ci/azure`) with:

- `Contributor` and `Role Based Access Control Administrator` (the stack creates role assignments for its own
  identities) on the subscription;
- `Key Vault Crypto Officer` on the subscription, to create the key;
- `Key Vault Secrets Officer` on the vault to write the initial secrets: the stack grants it to the deploying
  identity unless `grant_deployer_secrets_officer = false`.

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # subscription_id, webhook_providers, target_url, alert_email
terraform init -backend-config=storage_account_name=<state-account> -backend-config=resource_group_name=<state-rg>
terraform plan -out tfplan
terraform apply tfplan

for app in receiver processor; do
  (cd ../../src/$app && func azure functionapp publish "$(terraform output -json function_apps | jq -r .$app)" --python)
done
```

Role assignments take a few minutes to propagate; if the first apply fails creating Cosmos DB or a storage
account with a Key Vault access error, run `terraform apply` again.

Put the provider's signing secret in Key Vault (or read the generated one and give it to the provider), then send a
signed test event:

```bash
KV=$(terraform output -raw key_vault_name)
az keyvault secret set --vault-name "$KV" -n webhook-example --value "<secret from the provider>"
SECRET=$(az keyvault secret show --vault-name "$KV" -n webhook-example --query value -o tsv | cut -d' ' -f1)

URL="$(terraform output -raw webhook_base_url)/example"
ID="evt_$(date +%s)"; TS=$(date +%s); BODY='{"type":"payment.succeeded","amount":1999}'
SIG=$(printf '%s.%s.%s' "$ID" "$TS" "$BODY" | openssl dgst -sha256 -hmac "$SECRET" -binary | base64)
curl -s -X POST "$URL" -H 'content-type: application/json' -H "webhook-id: $ID" -H "webhook-timestamp: $TS" \
  -H "webhook-signature: v1,$SIG" -d "$BODY"   # {"status": "accepted"}, 202; the same again: "duplicate", 200
```

Reading the inbox needs a Cosmos DB data role for you; the stack grants people no data access. To replay dead
letters after fixing the cause, open the queue in the portal's Service Bus Explorer (it uses your Entra ID
identity, which needs *Azure Service Bus Data Owner* on the queue), select the messages in the dead-letter
subqueue and resubmit them: the processor skips the ones already processed.

`prod` differs only in sizes and protections: more and bigger instances (40 receivers, 5 processors), ten
deliveries before dead-lettering, 30-day inbox and point-in-time restore, ZRS storage, 365-day logs, a higher
backlog threshold and delete locks on the Cosmos DB account and the Service Bus namespace.

## Checks

```bash
../../../scripts/check.sh architectures/webhooks-integrations/azure   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with mocked `azurerm` and `random` providers: names and their length limits
(24 for storage and Key Vault, 44 for Cosmos DB), dead-lettering after five deliveries and on expiry, duplicate
detection, the dead-letter alert on the queue, serverless Cosmos DB partitioned by provider with the TTL from
`inbox_retention_days`, key-less Service Bus, Cosmos DB, Storage and Application Insights, one Key Vault role per
signing secret for the receiver and none for the processor, sender-only and receiver-only queue roles, inbox roles
on the container without delete (and without create for the processor), the processor closed to inbound calls,
instance caps, the stack key, prod locks and longer retention, and input validation. The function code compiles
(`python3 -m py_compile`); it was not run against Azure.
