# Event-driven architecture on Azure

The orders service writes each order and its `order.created` event to PostgreSQL in one transaction (the
transactional outbox). A Container Apps job relays the outbox to a Service Bus topic. Three consumers on Azure
Functions (Flex Consumption) read their own subscription: billing, notifications and analytics. No component
holds a key or a password: every hop uses its own managed identity and Entra ID.

```
               ┌──────────── Container Apps environment (VNet) ─────────────┐
client ──HTTP──▶ orders (Container App) ── one transaction ──▶ PostgreSQL Flexible Server
               │                                     orders + outbox    (private access, Entra only, CMK)
               │ relay (job, cron) ── SELECT … FOR UPDATE SKIP LOCKED ◀────────┘
               └──────┬───────────────────────────────────────────────────────┘
                      │ Data Sender on the topic only, MessageId = event ID
                      ▼
          Service Bus Standard topic "orders" (duplicate detection, Entra only)
            ├─ sub "billing"       [type = order.created] ─▶ Function billing       ─▶ table "charges" (row key = event ID)
            ├─ sub "notifications" [type = order.created] ─▶ Function notifications ─▶ table "sent" ─▶ Communication Services (optional)
            └─ sub "analytics"     [every event]          ─▶ Function analytics     ─▶ ADLS Gen2 "events" ─▶ Fabric (OneLake shortcut)
                each subscription: max deliveries → dead letters → queue "<consumer>-dlq" → metric alert → action group
```

## What gets created

| File | Resources |
|---|---|
| `stack/main.tf` | Resource group, optional `CanNotDelete` lock, derived names, the consumer list |
| `stack/network.tf` | VNet with two delegated subnets (Container Apps, PostgreSQL), one NSG each, the server's private DNS zone linked to the VNet |
| `stack/data.tf` | PostgreSQL Flexible Server (private access, Entra-only auth, stack key, TLS 1.3, idle-transaction timeout), `orders` database, Entra administrators (the migrations identity, optionally a group of people) |
| `stack/apps.tf` | Container Apps environment (workload profiles, VNet, mTLS); the orders service; the relay as a scheduled job (parallelism 1); the migrations as a manual job |
| `stack/bus.tf` | Service Bus Standard namespace (local auth off, TLS 1.2), topic with duplicate detection, one subscription per consumer (max deliveries, dead-lettering on expiry and filter errors, dead letters forwarded to a queue), `$Default` rule replaced by a type filter for billing and notifications, three dead-letter queues |
| `stack/consumers.tf` | Per consumer: storage account (no shared keys, CMK, infrastructure encryption), package container, Flex Consumption plan and Function App; the `charges` and `sent` tables; the ADLS Gen2 lake and its `events` container |
| `stack/identity.tf` | One user-assigned identity per component and every role assignment, each scoped to one resource (see below) |
| `stack/keyvault.tf` | Premium Key Vault (RBAC, purge protection), HSM key with yearly rotation, the encryption identity PostgreSQL and Storage use |
| `stack/monitoring.tf` | Log Analytics, workspace-based Application Insights (Entra ID ingestion only), diagnostic settings (Service Bus, PostgreSQL, Key Vault, functions, blobs, tables), action group and one dead-letter alert per consumer |
| `src/app/` | One image, three entry points: `orders.py` (HTTP, `POST /orders`), `relay.py`, `migrate.py`; `schema.sql` |
| `src/<consumer>/` | Function code (Python v2 model) for `billing`, `notifications` and `analytics` |

Who can do what:

| Identity | Role | Scope |
|---|---|---|
| `<name>-orders` | PostgreSQL role: `INSERT` on `orders` and `outbox` | database |
| `<name>-relay` | Azure Service Bus Data Sender; PostgreSQL role: `SELECT`, `DELETE`, `UPDATE (published_at)` on `outbox` | topic `orders`; database |
| `<name>-migrate` | PostgreSQL Entra administrator | server |
| `<name>-image-pull` | AcrPull (only when `container_registry_id` is set) | the registry |
| `<name>-<consumer>` | Azure Service Bus Data Receiver | its own subscription |
| | Storage Blob Data Owner (Functions host and package) | its own storage account |
| | Storage Table Data Contributor (billing, notifications) | its own table |
| | Storage Blob Data Contributor (analytics) | the `events` container |
| | Communication and Email Service Owner (notifications, optional) | the given Communication Services resource |
| | Monitoring Metrics Publisher | Application Insights |
| `<name>-cmk` | Key Vault Crypto Service Encryption User | the stack key |

## Choices

- **The event contract.** Every message body is the envelope
  `{"id", "type", "version", "source", "occurred_at", "key", "data": {"order_id", "customer_id", "amount_cents", "currency"}}`.
  The relay also sets `MessageId = id`, `Subject = type` and the application properties `type` and `version`.
  Additive changes keep `version`; a breaking change publishes a new version side by side (both rows in the
  outbox, or one per type) until every consumer has moved. Service Bus has no schema registry (Azure Schema
  Registry belongs to Event Hubs): keep the JSON Schema of each version next to the producer and review changes
  to it like an API.
- **Dedup key = the envelope `id`.** It is the outbox `event_id`, generated with the order and identical on every
  resend. Never deduplicate on the Service Bus message sequence number or lock token: they change on every
  delivery. Billing inserts its charge with row key = `id` (the write *is* the check); notifications inserts a
  marker first and removes it if the e-mail fails; analytics names the blob after `id`, so a duplicate overwrites
  itself. The topic's duplicate detection (`MessageId`, 10-minute window) drops most relay resends before they
  reach anyone, but consumers never rely on it.
- **Outbox with a polling relay, not CDC.** The relay locks a batch with `FOR UPDATE SKIP LOCKED`, sends it,
  marks it and commits; a crash in between means a resend, never a loss. It runs as a Container Apps job every
  minute. `relay_poll_seconds = 0` (dev) drains once per run: up to a minute of latency and a few seconds of
  compute. `50` (prod) keeps polling every second within the run: about a second of latency for roughly one
  always-on quarter vCPU. When polling load or latency matters, swap the relay for Debezium Server reading the
  logical replication slot; producer and consumers do not change. The relay deletes rows published more than
  7 days ago.
- **Cosmos DB as the serverless variant.** If the orders live in Cosmos DB, write the order and the event as two
  items in one transactional batch (same partition key: the order ID) and let a Function with a Cosmos DB
  trigger (change feed) publish to the topic. That removes PostgreSQL, the VNet and the relay job, and scales to
  zero; you give up SQL and the change feed delivers each item at least once, so the same dedup rules apply.
  PostgreSQL is the main option here because the website design and most order systems are relational.
- **One subscription, one Function App, one identity per consumer.** A subscription is an independent copy with
  its own lock, delivery count and backlog; each Function App has its own plan (Flex hosts one app per plan),
  instance cap and identity. Billing being slow or failing only grows the billing backlog. Adding a consumer is
  a new entry in `local.consumers` and a new folder in `src/`; the producer does not change.
- **Filter at the bus.** Billing and notifications only get `order.created` (correlation filter on `Subject`);
  the rule is named `$Default` to replace the catch-all rule Service Bus creates with every subscription.
  Analytics takes everything. Consumers reject a `(type, version)` they do not know by raising, so it ends in
  their dead-letter queue instead of disappearing.
- **Dead letters forwarded to a queue per consumer.** Azure Monitor counts dead-lettered messages per topic, not
  per subscription. Forwarding each subscription's dead letters to `<consumer>-dlq` makes them countable per
  consumer: an alert fires as soon as one has a message. Inspect and resubmit with Service Bus Explorer in the
  portal. Subscription backlog (lag) is not alerted here: add an alert on `ActiveMessages` for the topic, or a
  log query on the subscription runtime properties, once you know your normal lag.
- **Ordering.** Not guaranteed: the relay publishes in outbox order, but Functions process messages in parallel.
  For per-order ordering set `requires_session = true` on the subscriptions, send with `SessionId = key` (the
  order ID) and enable `isSessionsEnabled` on the trigger: messages of one order are then handled one at a time,
  different orders still in parallel.
- **Service Bus Standard, not Premium.** Topics need Standard or Premium. Standard costs a small base fee per
  hour plus operations; Premium (dedicated messaging units, from several hundred euros a month) adds private
  endpoints, customer-managed keys, VNet rules and larger messages. On Standard the namespace endpoint is public
  but accepts only Entra ID tokens of identities with a data role (`local_auth_enabled = false`).
- **Encryption.** In transit: TLS 1.3 to PostgreSQL (`verify-full` against the system CA bundle), TLS 1.2+ to
  Service Bus and Storage, mTLS between apps in the environment. At rest with the stack key (customer-managed,
  HSM, yearly rotation): PostgreSQL (orders and outbox), the lake and the consumers' storage accounts (charges,
  markers), plus infrastructure (double) encryption on Storage. Microsoft-managed keys: Service Bus (CMK is
  Premium-only; events are transient, the durable copies are encrypted with the stack key), Log Analytics (CMK
  needs a dedicated cluster with a 100 GB/day commitment) and Container Apps. PostgreSQL geo-redundant backups
  are off because with a CMK they need a second key vault in the paired region.
- **No password anywhere.** PostgreSQL accepts Entra ID only. The migrations job is the server's Entra
  administrator and creates one role per component with `pgaadauth_create_principal_with_oid`, so the orders
  service can only insert and the relay can only read and mark the outbox. Each process asks for a token with its
  own identity at connect time (`src/app/db.py`).
- **One image, a pull identity apart.** The orders service and both jobs run the same image with a different
  command. Pulling it from a private registry uses `<name>-image-pull`, not the runtime identities, the same split
  as an ECS execution role and task role. Registry and image build stay outside the stack (`container_registry_id`,
  `app_image`).
- **Orders service internal by default.** Its ingress is internal to the environment unless
  `orders_allowed_ip_ranges` is set, and then only those CIDRs get in. It stands for your existing application;
  before real clients put it behind API Management or Front Door with authentication (see `architectures/web-app`).
- **Consumers take no inbound calls.** They are triggered by Service Bus, so the app's inbound access defaults to
  deny; the deployment endpoint stays reachable with Entra ID (basic auth off). They do not join the VNet: they
  only reach Service Bus and Storage, both over Entra ID. With Service Bus Premium, add VNet integration and
  private endpoints for Service Bus and Storage, then close their public access.
- **Analytics to ADLS Gen2, not straight to Fabric.** The website design lands events in Microsoft Fabric. Fabric
  workspaces and capacities are not reasonably managed with azurerm, and a capacity bills by the hour. The
  analytics Function writes each event as a JSON blob under `<type>/v<version>/dt=<date>/` in an ADLS Gen2
  container; a OneLake shortcut in your Fabric lakehouse reads it in place. At high volume, Event Hubs with
  Fabric Eventstream fits better than a Function per event.
- **E-mail through an existing Communication Services resource.** azurerm would store the Communication Services
  access keys in the state, and they cannot be disabled, so the stack does not create one: pass `id`, `endpoint`
  and a verified `sender` in `communication_service`. The built-in role is broader than "send e-mail"; replace it
  with a custom role if your tenant has defined one. Events carry the customer ID, not the address: implement
  `customer_address()` against the service that owns customer data. Until then the consumer logs the e-mail.
- **Receiver role and scaling.** The consumers use Azure Service Bus Data Receiver on their subscription. If
  Flex Consumption does not scale out on backlog in your region, the documented fallback is Azure Service Bus
  Data Owner on the same subscription.
- **Left out:** the container registry and image build, API Management/Front Door in front of the orders
  service, CI identities (`architectures/iam-keyless-ci`), Fabric, Service Bus Premium networking, backups beyond
  PostgreSQL PITR, and dashboards.

## What drives the cost

Fixed: PostgreSQL compute and storage (Burstable B1ms in dev; General Purpose with a zone-redundant standby in
prod, the largest item), the Service Bus Standard base fee, the Premium Key Vault HSM key, and in prod the relay
job polling most of every minute plus two always-on orders replicas. Variable: Service Bus operations, function
executions × instance memory, Container Apps vCPU-seconds, Storage transactions and capacity, Log Analytics
ingestion. Dev scales the orders service and the consumers to zero; the relay costs a few seconds of compute per
minute.

## Deploy

Prerequisites: Terraform ≥ 1.11, the Azure CLI, Azure Functions Core Tools v4, an Azure Container Registry, the
`Microsoft.App`, `Microsoft.ServiceBus`, `Microsoft.DBforPostgreSQL` and `Microsoft.Web` providers registered,
and an identity that can create resources and role assignments (yours, or the CI identity from
`architectures/iam-keyless-ci/azure`) plus `Key Vault Crypto Officer` to create the key.

```bash
# 1. Image (orders, relay, migrations)
az acr build -r <registry> -t event-driven:1 src/app

# 2. Infrastructure
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # subscription_id, app_image, container_registry_id, alert_email …
terraform init -backend-config=storage_account_name=<state-account> -backend-config=resource_group_name=<state-rg>
terraform plan -out tfplan
terraform apply tfplan

# 3. Tables and database roles (after every deploy that changes schema.sql)
RG=$(terraform output -raw resource_group_name)
az containerapp job start -g "$RG" -n "$(terraform output -raw migrate_job_name)"

# 4. Consumers
for c in billing notifications analytics; do
  (cd ../../src/$c && func azure functionapp publish "$(terraform output -json consumer_function_apps | jq -r .$c)" --python)
done
```

Role assignments take a few minutes to propagate; if the first apply fails on Key Vault or Storage access, run
`terraform apply` again.

Try it (with your IP in `orders_allowed_ip_ranges`):

```bash
curl -s -X POST "$(terraform output -raw orders_url)/orders" -H 'content-type: application/json' \
  -d '{"customer_id":"c-1","amount_cents":1999,"currency":"EUR"}'
az containerapp job start -g "$RG" -n "$(terraform output -raw relay_job_name)"   # or wait a minute
az storage blob list --auth-mode login --account-name "$(terraform output -raw lake_account_name)" -c events -o table
```

Reading the lake and the tables needs a data role for you (Storage Blob/Table Data Reader); the stack does not
grant people data access.

`prod` differs only in sizes and protections: two to ten orders replicas, a zone-redundant environment, the relay
polling every second, General Purpose PostgreSQL with a zone-redundant standby and 35-day PITR, ten deliveries
before dead-lettering, bigger and more consumer instances, ZRS storage, 365-day log retention and a delete lock
on the resource group.

## Checks

```bash
../../../scripts/check.sh architectures/event-driven/azure   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked azurerm provider: names and their length limits, one
subscription and dead-letter queue per consumer with dead-lettering on expiry and filter errors, duplicate
detection, type filters, one alert per dead-letter queue, role scopes (sender on the topic only, each receiver
on its own subscription, each consumer on its own table or container, the migrations identity as the only
database administrator), key-less and CMK-encrypted storage and PostgreSQL with TLS 1.3, private Entra-only
PostgreSQL, internal orders ingress, prod protections and input validation. The app image was built locally and
`schema.sql` plus the role grants were exercised against PostgreSQL 17 (the relay role cannot read `orders`).
