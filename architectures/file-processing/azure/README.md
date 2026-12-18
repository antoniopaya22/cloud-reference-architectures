# File upload and processing on Azure

An API on Azure Functions hands out user delegation SAS URLs, browsers upload straight to Blob Storage,
Defender for Storage scans every upload, and only its verdict (through Event Grid and a storage queue) starts the
processor, which reads the text with Document Intelligence and keeps status and text in Table Storage. No keys
anywhere: every hop authenticates with a managed identity and Entra ID, and one customer-managed key in Key Vault
encrypts the four storage accounts.

```
browser ─1 POST /uploads──▶ Function App "api" ──▶ Table "files" (pending)
   │                         │ user delegation SAS: create-only, one blob, 5 min
   └─2 PUT incoming/<tenant>/<id>──▶ uploads account (DMZ) ──3 on-upload scan──▶ Defender for Storage
                                                                                  │ verdict
                    Event Grid topic "scan-results" ◀─────────────────────────────┘
                      └─▶ queue "scan-results" (files account; dead letters → blobs, alert)
                            └─▶ Function App "processor" (queue trigger, max instances)
                                  ├─ Malicious        → quarantine container, status rejected
                                  ├─ Not Scanned/Error → status review (expires in incoming)
                                  └─ No threats found → clean container → Document Intelligence (Read)
                                                         → Table "files" (done, pages, text)
```

## What gets created

| File | Resources |
|---|---|
| `stack/storage.tf` | Uploads account (`incoming` container, browser CORS, lifecycle) and files account (`clean`, `quarantine`, `deadletter` containers, `scan-results` and poison queues, `files` table, lifecycle); Defender for Storage on-upload scanning with a monthly cap; optional `CanNotDelete` lock |
| `stack/events.tf` | Event Grid custom topic for scan results; subscription filtered to verdicts on `incoming`, delivered to the queue with an identity, dead-lettered to blobs |
| `stack/functions.tf` | Two Flex Consumption plans and apps (Python 3.13), each with its own host storage account (CMK, no shared keys) and package container; optional App Service authentication on the API; HTTP closed on the processor |
| `stack/ocr.tf` | Document Intelligence account (`FormRecognizer`, local auth disabled, custom subdomain, outbound access restricted) |
| `stack/identity.tf` | Identities for the API, the processor and Event Grid delivery; a create-only blob role; every data-plane role scoped to one container, queue or table |
| `stack/keyvault.tf` | Premium Key Vault (RBAC, purge protection), HSM key with yearly rotation, the encryption identity the storage accounts use |
| `stack/monitoring.tf` | Log Analytics, workspace-based Application Insights (Entra ID ingestion only), diagnostic settings, action group, metric alerts on undelivered scan results, log alerts on function failures, malware verdicts and poison messages |
| `src/api/` | `POST /uploads` (validates, records `pending`, returns the SAS) and `GET /uploads/{file_id}` |
| `src/processor/` | Queue trigger: claims the record, moves the blob, checks size and magic bytes, calls the Read model, stores the result |

## Choices

- **Scanning is the gate, not a side branch.** The processor never listens to `BlobCreated`; it is fed only by
  Defender's `Microsoft.Security.MalwareScanningResult` events, filtered to the `incoming` container. Anything that
  is not `No threats found` (`Malicious`, `Not Scanned`, `Error`, timeouts) never reaches OCR. Defender also writes
  blob index tags, but Microsoft documents them as not tamper-proof, so nothing relies on them.
- **Two data accounts (DMZ pattern).** Browsers can only reach `incoming` in the uploads account; clean files,
  quarantine, the queue and the table live in a second account no SAS is ever issued for. Defender is enabled on
  the uploads account only, so each file is scanned once (moving it to `clean` would otherwise trigger a second,
  billed scan) and the browser CORS rules stay on the account that needs them.
- **User delegation SAS, create-only.** The API's identity has `Storage Blob Delegator` on the uploads account and
  a custom role with just `blobs/write` and `blobs/add/action` on `incoming`. A user delegation SAS never grants more
  than the intersection of its own permissions and the signer's RBAC, so even a mistake in the code cannot hand out
  read or delete. The SAS carries `c` only (new blob, no overwrite), one blob name the server chose, HTTPS only and a
  five-minute expiry. A SAS cannot cap size: the processor sends anything over `max_upload_mb` to `review`.
- **Event Grid → storage queue → function, not Event Grid → function.** An Azure Function endpoint must exist and
  answer validation when the subscription is created, which ties `terraform apply` to a code deployment. With a
  queue in between the infrastructure deploys first, upload spikes wait in the queue instead of hitting Document
  Intelligence, the Functions host retries each message (`maxDequeueCount` 5) and Event Grid dead-letters what it
  cannot deliver. It is the "queue as a buffer" extension at the price of a storage queue.
- **Least privilege per identity.** The processor can read and delete in `incoming`, create and read in `clean`, only
  create in `quarantine` (it cannot read malware back), process messages on its queue, read and write the `files`
  table and call Document Intelligence. It has no delegator role and cannot mint SAS tokens. The Event Grid
  identity can only send to the queue and write dead letters. Each app has its own host storage account: an identity
  that can write a host account can replace that app's code.
- **Idempotent processing.** Delivery is at least once. The processor claims the record with an ETag-conditioned
  update and skips verdicts for a blob ETag that is already `done` or `rejected`; a retry after a crash finds the
  blob already in `clean` and carries on. After the last attempt the record is set to `failed`.
- **Document Intelligence Read model.** The cheapest model that returns text and page count. The processor sends the
  bytes in the request (no SAS for the service to fetch, so outbound access is restricted) and deletes the analyze
  result, which the service would otherwise keep for 24 hours. It stays on Microsoft-managed keys: customer-managed
  keys on Azure AI services cannot be set at creation, add a system identity of their own and pin a key version you
  must update by hand after every rotation.
- **Table Storage for status and text.** Key-less (Entra ID), on the stack key through the account, pennies per month
  and keyed by tenant (partition) and file id (row), so another tenant's file is simply "not found". String
  properties hold 64 KiB, so the text is cut at 30 000 characters with `truncated: true`; write the full text to a
  results container if you need it. Table Storage has no TTL: records for SAS that were never used stay `pending`
  past `expires_at`.
- **Lifecycle.** Whatever is still in `incoming` after `incoming_retention_days` (never uploaded completely, never
  scanned, not scannable, too big, wrong type) is deleted; `quarantine` and `clean` expire on their own schedules,
  dead letters after 30 days. Block blobs have no "abort incomplete multipart upload" rule: blocks staged without a
  `Put Block List` are garbage-collected by the service after seven days.
- **Topic key auth stays on by default.** Defender for Storage publishes to the custom topic with its own service
  identity, but Microsoft's setup steps still show the topic key and the troubleshooting page mentions both. Set
  `event_grid_local_auth_enabled = false` once you have seen verdicts arrive without it. The topic must accept public
  network traffic: Defender cannot deliver to private-endpoint-only topics.
- **Tenants.** With `api_auth_client_id` set, App Service authentication validates Entra ID tokens for that app
  registration before the code runs and the caller's object ID becomes the blob prefix. Without it the API is open
  and every upload goes under `public/`, which is enough to try the flow but not for real data.
- **Deviations from the case diagram.** The case lists Container Apps for the API and PostgreSQL for results. Here
  the API is a Function App (one HTTP function issuing SAS does not justify a container environment) and results go
  to Table Storage (a status row per file, no relational queries); move to Container Apps and PostgreSQL Flexible
  Server when the API grows or you need to query results. `dev` matches the "minimum" tier (Flex Consumption, Read
  model, Defender on upload); `prod` adds the balanced tier's protections that fit this design (queue buffer,
  zone-redundant storage, longer retention, a delete lock) but keeps Table Storage and the synchronous Read call.
- **No VNet.** Browsers must reach the uploads account and Defender must reach the topic. The function apps, the
  files account, Document Intelligence and Key Vault keep public endpoints protected by Entra ID; add VNet
  integration and private endpoints to them if your policy requires it.

## What drives the cost

Defender for Storage per protected account plus per GB scanned (capped by `malware_scan_cap_gb_per_month`; above the
cap files are not scanned and go to `review`), Document Intelligence per page (Read is the cheapest model), function
execution time × instance memory, storage capacity and transactions (including the index-tag writes of each scan),
Event Grid operations, Log Analytics ingestion and a fixed monthly fee for the HSM key. With no uploads the stack
costs little more than the Defender account fee and the key.

## Deploy

Prerequisites: Terraform ≥ 1.11, Azure CLI, Azure Functions Core Tools v4, the `Microsoft.EventGrid` and
`Microsoft.Security` resource providers registered, a region where Defender for Storage malware scanning is
available, and an identity that can apply it (your own, or the CI identity from `architectures/iam-keyless-ci/azure`)
with:

- `Contributor`, `Role Based Access Control Administrator` (the stack assigns roles to its own identities) and the
  right to create custom role definitions (`Microsoft.Authorization/roleDefinitions/write`, part of `Owner` and
  `User Access Administrator`) on the subscription or resource group;
- `Key Vault Crypto Officer`, to create the key;
- `Security Admin`, to configure Defender for Storage on the account.

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # set subscription_id (and cors_allowed_origins, alert_email)
terraform init -backend-config=storage_account_name=<state-account> -backend-config=resource_group_name=<state-rg>
terraform plan -out tfplan
terraform apply tfplan
```

Role assignments take a few minutes to propagate. If the first apply fails creating a storage account with a Key
Vault access error, run `terraform apply` again.

Publish both apps (remote build on the platform), then try the flow:

```bash
(cd ../../src/api && func azure functionapp publish "$(terraform output -raw api_function_app_name)" --python)
(cd ../../src/processor && func azure functionapp publish "$(terraform output -raw processor_function_app_name)" --python)

API=$(terraform output -raw api_url)
RESP=$(curl -s -X POST "$API/uploads" -H 'content-type: application/json' \
  -d "{\"filename\":\"scan.png\",\"content_type\":\"image/png\",\"size\":$(stat -c%s scan.png)}")
curl -s -X PUT "$(echo "$RESP" | jq -r .upload.url)" -H 'x-ms-blob-type: BlockBlob' -H 'content-type: image/png' --data-binary @scan.png
sleep 30
curl -s "$API/uploads/$(echo "$RESP" | jq -r .file_id)" | jq '{status, pages, text}'
```

Upload the EICAR test string the same way (declared as `image/png`) to see a `rejected` status, the blob in
`quarantine` and the malware alert.

`prod` differs only in sizes and protections: bigger and more instances, zone-redundant storage, longer quarantine,
clean-file and log retention, a 30-day soft-delete window, a higher scanning cap and a delete lock on the files
account.

Set `key_vault_allowed_ip_ranges` to close the Key Vault firewall to everything but your runners' egress
addresses; Terraform reads the key on every plan.

## Checks

```bash
../../../scripts/check.sh architectures/file-processing/azure   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked `azurerm` provider: names within the 24-character limits, key-less
storage on the stack key (including table and queue), Entra-only Document Intelligence, Defender scanning wired to
the topic, verdict-only and `incoming`-only delivery with dead-lettering, lifecycle and CORS, the create-only role
and its scopes for the API, the processor's least privilege (no SAS, write-only quarantine, closed HTTP, instance
cap), production lock and authentication, and input validation are verified without a subscription.
