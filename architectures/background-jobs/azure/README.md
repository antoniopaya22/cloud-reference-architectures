# Background jobs on Azure

A Container App (the API) and a scheduled Container Apps job send jobs to a Service Bus Standard queue; an
event-driven Container Apps job, scaled by KEDA on the queue length and down to zero, processes them, writes the
result to Blob Storage and the status to Table Storage. Jobs that keep failing land in the queue's dead-letter
subqueue and raise an alert. There are no keys or connection strings anywhere: every component has its own
managed identity with a role on one queue, table or container.

```
client ──HTTPS──▶ Container App "api" ──send──┐                       ┌──▶ Blob "results/<job_id>.json"  (CMK)
                   │ records "pending" ─────┐  ▼                       │
scheduled job "cron" ──send "nightly-report:<date>"──▶ Service Bus queue "jobs" ──receive──▶ job "work" ──┤
                   (UTC cron)               │     │ peek-lock, duplicate detection       (KEDA: 0..N)   │
                                            │     └─ after N deliveries ─▶ $DeadLetterQueue ──▶ alert   │
                                            └──────────────────▶ Table "jobs" (status, CMK) ◀────────────┘
```

## What gets created

| File | Resources |
|---|---|
| `stack/queue.tf` | Service Bus namespace (Standard, local auth disabled, TLS 1.2) and the `jobs` queue: max delivery count, lock duration, TTL with dead-lettering on expiry, duplicate detection |
| `stack/apps.tf` | Container Apps environment (Consumption profile, logs to Azure Monitor); the API container app (scale to zero, optional IP allow list); the worker as an event-driven job with an `azure-servicebus` scale rule; the scheduler as a cron-triggered job |
| `stack/data.tf` | Storage account (shared keys disabled, CMK, versioning, soft delete) with the `results` container, the `jobs` status table and a lifecycle policy that expires results |
| `stack/identity.tf` | Identities for the API, the worker, the scheduler and the KEDA scaler; data-plane roles on the queue, the table and the container only; optional `AcrPull` |
| `stack/keyvault.tf` | Premium Key Vault (RBAC, purge protection), HSM key with yearly rotation, the encryption identity Storage uses |
| `stack/monitoring.tf` | Log Analytics workspace (no shared-key ingestion), diagnostic settings for the environment, Service Bus, Key Vault, blobs and tables; action group; alerts on dead-lettered messages and on a backlog that does not drain |
| `stack/main.tf` | Resource group, naming, optional delete locks on the namespace and the storage account |
| `src/` | One Python image with three entry points: `serve` (API), `work` (worker), `enqueue <type>` (scheduler) |

## Choices

- **Contract.** A message is `{"job_id", "type", "params"}`: a reference to the work, never the data. `job_id` is
  the idempotency key: the API generates a UUID, the scheduler uses `<type>:<UTC date>`. The worker skips a job
  whose status is already `succeeded`, writes the result, updates the status and only then completes the message.
- **Service Bus Standard, Entra ID only.** Every queue has a dead-letter subqueue; after
  `queue_max_delivery_count` deliveries (5) a message moves there, and expired messages too. `MessageId = job_id`
  plus duplicate detection makes the broker drop a second enqueue of the same job within the window, which is
  what stops a retried scheduler run from enqueuing the same period twice. Local (SAS) auth is disabled, so there
  is no connection string to leak. Premium would add customer-managed keys, private endpoints and isolation for a
  fixed cost per messaging unit; messages here only carry IDs, so Standard is the right default.
- **Retries.** A failed job is not abandoned: its message stays locked and comes back when the execution has ended and the lock
  expires, so the delay between attempts is about `queue_lock_duration` (1 minute). That is a fixed back-off; for a growing one, have
  the worker complete the message and send a copy as a Service Bus scheduled message with an increasing delay
  (see the case's "Delayed retry" extension). Long jobs keep their lock with the SDK's `AutoLockRenewer`.
- **Worker as an event-driven Container Apps job, not an app.** KEDA starts one execution per
  `worker_messages_per_execution` waiting messages, up to `worker_max_executions`, and none when the queue is
  empty, so idle cost is zero in every environment. Each execution drains its share and exits; a job, unlike a
  scaled app, is never stopped mid-message by a scale-in. `worker_timeout_seconds` must cover that many jobs.
  `worker_max_executions` is also the rate control towards downstream services.
- **The scaler has its own identity, with Data Owner on the queue.** KEDA's `azure-servicebus` scaler reads the
  queue's message count through the Service Bus management API, which requires the *Manage* right: with Entra ID
  that is **Azure Service Bus Data Owner** (Microsoft's KEDA guides assign that role). It is scoped to the `jobs`
  queue and given to a separate identity referenced only by the scale rule (`identity_id`), so the worker identity
  stays receive-only. Be aware that Container Apps exposes every identity assigned to a job to its containers, so
  this separation is about clarity and audit, not a hard boundary: code in the worker image could ask for a token
  for the scaler identity. If that matters, keep the worker image under the same review as the infrastructure.
- **Least privilege per component.** API: *Data Sender* on the queue and *Storage Table Data Contributor* on the
  status table. Worker: *Data Receiver* on the queue, the same table role, *Storage Blob Data Contributor* on the
  `results` container. Scheduler: *Data Sender* on the queue, nothing else. All scopes are single entities, never
  the namespace or the account. Built-in roles still include delete (entities, blobs); a write-only custom role
  would need Owner or User Access Administrator to create, which the CI deploy identity should not have. An ABAC
  condition on the blob role assignment can deny delete if you need it.
- **Table Storage for status, not Cosmos DB.** The status store only needs point reads and writes by `job_id`.
  A table in the results storage account costs fractions of a cent, shares its customer-managed key
  (`table_encryption_key_type = "Account"`), takes an RBAC role scoped to that one table, and adds no service to
  run. The site's diagram shows PostgreSQL for status; on Azure that is a Flexible Server running all month. Move to
  Cosmos DB (serverless) or PostgreSQL when you need queries across jobs (by type, by state, by date) or a unique
  constraint over something other than the key.
- **Customer-managed key where it is cheap.** Results and status use the stack key through the encryption
  identity. Service Bus Standard and Log Analytics stay on Microsoft-managed keys (CMK needs Premium and a dedicated
  cluster respectively).
- **No VNet.** Service Bus Standard has no private endpoints, so the workers would reach it over the public endpoint
  anyway; everything authenticates with Entra ID. With Service Bus Premium, add a VNet-integrated environment and
  private endpoints for Service Bus, Storage and Key Vault.
- **Scheduler.** A scheduled Container Apps job runs `enqueue nightly-report` on `schedule_cron`, evaluated in UTC.
  It never does the work itself, so the periodic job gets the queue's retries, dead-lettering and the worker's
  scaling. Container Apps has no "forbid overlap" setting; enqueuing takes seconds, so runs never overlap, and the
  period key makes a duplicate harmless.
- **Alerts.** Any dead-lettered message raises a severity-2 alert. Service Bus has no "age of the oldest message"
  metric, so the second alert fires when active messages stay above `backlog_alert_threshold` for 15 minutes:
  workers stuck, capped or failing. Set `alert_email` to receive them.
- **Public API on purpose.** The sample has no authentication so it can be tried right away; narrow it with
  `api_allowed_ip_ranges` and add Container Apps authentication (Entra ID) or a gateway before real data.
- **Images.** One image (`app_image`) for the three components. With `acr_id`, each identity pulls with `AcrPull`
  (no registry passwords). CI deploys new images (`az containerapp update` / `az containerapp job update`), so
  Terraform ignores image changes after creation.

## What drives the cost

The Service Bus Standard namespace has a fixed hourly base charge (around ten US dollars a month, including the
first 13 million operations); beyond that, Container Apps vCPU-seconds and GiB-seconds while the API or a job
execution runs (with a monthly free grant), storage transactions and capacity, Log Analytics ingestion and the HSM
key's monthly fee. With no jobs the stack costs the namespace base, the key and a few cents of storage.

## Deploy

Prerequisites: Terraform ≥ 1.11, Azure CLI, an Azure Container Registry (or any registry the jobs can pull from
anonymously), and an identity that can apply it (your own, or the CI identity from
`architectures/iam-keyless-ci/azure`) with:

- `Contributor` and `Role Based Access Control Administrator` (the stack creates role assignments for its own
  identities) on the subscription;
- `Key Vault Crypto Officer` on the subscription, to create the key (management-plane roles do not include it).

```bash
cd environments/dev
az acr build --registry acmejobs --image background-jobs:0.1.0 ../../src   # build the image first
cp terraform.tfvars.example terraform.tfvars   # set subscription_id, app_image, acr_id, alert_email
terraform init -backend-config=storage_account_name=<state-account> -backend-config=resource_group_name=<state-rg>
terraform plan -out tfplan
terraform apply tfplan
```

Role assignments take a few minutes to propagate. If the first apply fails creating the storage account with a
Key Vault access error, or the first job executions log `401`, wait and run `terraform apply` again.

```bash
API=$(terraform output -raw api_url)
JOB=$(curl -s -X POST "$API/jobs" -H 'content-type: application/json' -d '{"type":"report","params":{"month":"2026-11"}}' | jq -r .job_id)
sleep 60; curl -s "$API/jobs/$JOB"        # status "succeeded", result "results/<job_id>.json"

# A type the worker does not know fails five times and ends in the dead-letter subqueue (and the alert fires).
curl -s -X POST "$API/jobs" -H 'content-type: application/json' -d '{"type":"unknown"}'
az servicebus queue show -g "$(terraform output -raw resource_group_name)" \
  --namespace-name "$(terraform output -raw servicebus_namespace | cut -d. -f1)" -n jobs --query countDetails

# Run the scheduler now instead of waiting for the cron.
az containerapp job start -g "$(terraform output -raw resource_group_name)" -n "$(terraform output -raw scheduler_job_name)"
```

To replay dead-lettered jobs after fixing the cause, receive them from `jobs/$DeadLetterQueue` and send them again
to `jobs` (Service Bus Explorer in the portal does this with your own Entra ID identity and a *Data Owner* role).

`prod` differs only in sizes and protections: a warm API replica, more and bigger worker executions, longer
retention of results and logs, zone-redundant storage and delete locks on the namespace and the storage account.

## Checks

```bash
../../../scripts/check.sh architectures/background-jobs/azure   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked `azurerm` provider: names (including the 24- and 32-character
limits), dead-lettering after five deliveries, duplicate detection, the dead-letter alert, the exact role and scope
of every identity (sender, receiver, scaler), the scaler identity on the scale rule, scale to zero and the execution
cap, key-less Service Bus and storage, the customer-managed key and its rotation, result expiry, the production
locks and input validation are verified without a subscription.
