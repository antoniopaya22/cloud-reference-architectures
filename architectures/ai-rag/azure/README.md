# Production AI with RAG on Azure

An orchestrator on Azure Container Apps answers questions from your own documents: it validates the caller's
Entra ID token, retrieves the top-k chunks from Azure AI Search **filtered by the caller's groups inside the
query**, and calls a model deployed in Microsoft Foundry whose Content Safety policy screens the prompt (including
Prompt Shields for jailbreaks and for instructions hidden in the retrieved documents) and the answer. Ingestion is
a Container Apps job fed by blob events. No keys anywhere, and every data service is reachable only through a
private endpoint.

```
user ──Entra ID token──▶ Container App "rag-api" ──private endpoint──▶ Foundry: chat deployment + Content Safety
                          │ validates token, groups    │                         embeddings deployment
                          │                            └─private endpoint──▶ AI Search index (filter: allowed_groups)
                          └──▶ Application Insights (OpenTelemetry traces; prompts only if log_prompts)

Blob "documents" ──Event Grid──▶ queue "ingest" ──KEDA──▶ Container Apps job "rag-ingest"
 (allowed_groups metadata)                                  chunk → embed → upsert chunks with their groups
```

## What gets created

| File | Resources |
|---|---|
| `stack/ai.tf` | Foundry resource (`AIServices` account, custom subdomain, local auth off, no public network, no outbound), Content Safety policy (harm filters on prompt and completion, Prompt Shields for jailbreaks and indirect attacks, protected material), chat and embedding deployments with pinned versions |
| `stack/search.tf` | Azure AI Search (Basic by default), RBAC only, no public network. The index is created by `src/ingest` |
| `stack/storage.tf` | Documents storage account (Entra ID only, customer-managed key, versioning and soft delete, firewall), `documents` container, `ingest` queue, Event Grid system topic and subscription delivering `BlobCreated`/`BlobDeleted` to the queue with its identity |
| `stack/compute.tf` | Container Apps environment in the VNet (internal load balancer unless `public_ingress`), orchestrator app, event-driven ingestion job (azure-queue scaler with managed identity), manual index setup job |
| `stack/identity.tf` | One identity per component and their role assignments (see Choices), Event Grid's queue sender role, optional `AcrPull` and deployer upload role |
| `stack/auth.tf` | Entra ID application the users get tokens for: `ask` scope, security groups in the token, assignment required, Azure CLI pre-authorised |
| `stack/network.tf` | VNet, apps and private-endpoint subnets with NSGs, private endpoints and DNS zones for Foundry, AI Search, blob and queue, private DNS for the internal environment |
| `stack/keyvault.tf` | Premium Key Vault (RBAC, purge protection, firewall), HSM key with yearly rotation, the encryption identity Storage uses |
| `stack/monitoring.tf` | Log Analytics, workspace-based Application Insights (Entra ID ingestion only), diagnostic settings for Foundry, AI Search, Key Vault, blobs and queue |
| `src/orchestrator/` | FastAPI app: `GET /healthz`, `POST /ask` |
| `src/ingest/` | `ingest.py run` (drain the queue, chunk, embed, index) and `ingest.py create-index` |

## Choices

- **Microsoft Foundry resource.** Azure AI Foundry was renamed Microsoft Foundry in late 2025; the resource is a
  Cognitive Services account of kind `AIServices`, which serves Azure OpenAI models, other providers' models
  (Claude among them) and Content Safety from one endpoint. Deployments are variables: name, model, version,
  deployment type and capacity. The defaults are `gpt-4.1-mini` and `text-embedding-3-small` as
  `DataZoneStandard` (processing stays in the EU data zone); check what your region offers with
  `az cognitiveservices model list -l <region>`. The default region is `swedencentral`, the EU region with the
  widest model catalogue. Versions are pinned (`NoAutoUpgrade`): a model change is a code change that has to pass
  your evaluation set.
- **Guardrails inside the model call.** The Content Safety policy on the chat deployment blocks harmful content
  in the prompt and the answer, jailbreak attempts (Prompt Shields) and indirect attacks: the orchestrator wraps
  the retrieved chunks in `<documents>` so instructions planted in a document are detected as such. A blocked
  prompt never reaches the model. The orchestrator records each verdict as a `guardrail.input` /
  `guardrail.output` span and returns `blocked: true` with the stage. *Deviation:* the input check runs after
  retrieval, not before. Calling the separate Prompt Shields API first would need `Cognitive Services User`,
  which allows every data action on the account; retrieval is read-only and already limited to what the caller
  may see, so nothing leaks by retrieving first. Business rules ("never quote prices") are your own code and tests.
- **Permissions in the query.** Each blob carries `allowed_groups` metadata (Entra ID group object IDs). The job
  copies it to every chunk; the orchestrator takes the caller's groups from the validated token and queries with
  `allowed_groups/any(g: search.in(g, '…'))` and `vector_filter_mode = preFilter`, so the top-k is computed only
  among chunks the caller may see. No `allowed_groups`, no indexing; no groups in the token, no retrieval. AI
  Search also has native document-level access control in preview (it can check the user's token itself); the
  explicit field works today and on any source.
- **Token validation in the orchestrator.** Container Apps built-in authentication cannot be configured with the
  `azurerm` provider, so the app validates the Entra ID access token itself (signature, issuer, audience) and
  reads the `groups` claim; clients cannot forge it. The application requires user assignment and emits security
  groups (`group_membership_claims`). Users in more than 200 groups get an overage marker instead of the list and
  are denied; use `ApplicationGroup` claims (groups assigned to the app) if that happens to you.
- **Private by default.** Foundry, AI Search and the documents account are reached through private endpoints from
  the Container Apps environment. In `prod` the environment has an internal load balancer: the orchestrator is
  reachable only from the VNet and peered networks (link the environment's private DNS zone to your hub). `dev`
  sets `public_ingress = true` so you can try it from a laptop; every call still needs a token. The documents
  account and Key Vault keep a firewall that only admits `deployer_ip_ranges` (uploads, Terraform) and trusted
  services (Event Grid, Storage encryption).
- **Least-privilege identities.** Azure RBAC cannot scope a role to one model deployment, only to the account, so
  keep the Foundry account for this application. Search roles are scoped to the index.

  | Identity | Roles |
  |---|---|
  | orchestrator | `Cognitive Services OpenAI User` (account), `Search Index Data Reader` (index), `Monitoring Metrics Publisher` |
  | ingestion job | `Storage Blob Data Reader` (container), `Storage Queue Data Message Processor` + `Reader` (queue), `Cognitive Services OpenAI User` (account), `Search Index Data Contributor` (index), `Monitoring Metrics Publisher` |
  | index setup job | `Search Service Contributor` (search service), only to create or change the index definition |
  | Event Grid topic | `Storage Queue Data Message Sender` (queue) |

- **Ingestion as a Container Apps job, not Azure Functions** (the diagram's default). A blob-triggered Flex
  Consumption function needs an Event Grid webhook with a function key and must be published before the
  subscription can be created; the job reuses the orchestrator's environment, VNet and image tooling, scales on
  queue length with its managed identity, and the queue gives retries (5 attempts) and buffering for bulk loads.
  Changing a document's `allowed_groups` means uploading it again (metadata-only changes emit no event).
- **AI Search, not PostgreSQL.** The diagram's dedicated search engine: hybrid (keyword + vector) retrieval and the
  semantic ranker one setting away. For a first internal assistant the cheaper tier is Azure Database for
  PostgreSQL Flexible Server with `pgvector` and the same `allowed_groups` column (see `architectures/web-app/azure`
  for a private, Entra-only server).
- **Prompts are not logged.** Traces carry sizes, token counts, model and latency; prompt and answer text only
  with `log_prompts = true`. Microsoft's abuse monitoring may still store flagged prompts for up to 30 days unless
  you are approved for modified abuse monitoring.
- **Customer-managed key where it matters.** Documents and the queue use the stack key. The Foundry account keeps
  no data at rest in this design (no files, batches or agents) and the index can be rebuilt from the documents;
  both accept a customer-managed key when your rules require it.
- **Keys in state.** `azurerm` stores the access keys of the Foundry and Search accounts as computed attributes
  even with local auth disabled; they are rejected by both services, but treat the state as sensitive anyway.

## What drives the cost

Tokens: input (question plus top-k chunks, so `top_k` and chunk size are cost settings) and output on the chat
deployment, and embeddings at ingestion and per question. AI Search bills a fixed amount per search unit
(replicas × partitions) even with no traffic: Basic with one replica in `dev`, two in `prod`. Private endpoints
are billed per hour and per GB (four here). Container Apps bill per vCPU-second and GiB-second (`dev` scales the
orchestrator to zero; `prod` keeps two replicas), plus Log Analytics ingestion and the HSM key.

## Deploy

Prerequisites: Terraform ≥ 1.11, Azure CLI, Docker or `az acr build`, an Azure Container Registry, and an identity
that can apply it (your own, or the CI identity from `architectures/iam-keyless-ci/azure`) with:

- `Contributor` and `Role Based Access Control Administrator` on the subscription; for the CI identity, add the
  roles in the table above, `AcrPull` and `Key Vault Crypto Service Encryption User` to `apply_assignable_roles`;
- `Key Vault Crypto Officer`, to create the key (management-plane roles do not include it);
- Microsoft Graph `Application.ReadWrite.OwnedBy`, to create the Entra ID application;
- quota for the chosen models and deployment type in the region.

```bash
# images, from this folder (ACR builds them; no local Docker needed)
az acr build -r acmeregistry -t ai-rag/orchestrator:0.1.0 src/orchestrator
az acr build -r acmeregistry -t ai-rag/ingest:0.1.0 src/ingest

cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # subscription, your IP, registry and image names
terraform init -backend-config=storage_account_name=<state-account> -backend-config=resource_group_name=<state-rg>
terraform plan -out tfplan
terraform apply tfplan
```

Role assignments take a few minutes to propagate; if the first apply fails creating the storage account with a
Key Vault access error, run `terraform apply` again. Then create the index, assign yourself to the application and
upload a document readable by one of your groups:

```bash
RG=$(terraform output -raw resource_group_name)
az containerapp job start -g "$RG" -n "$(terraform output -raw index_setup_job_name)"

# Entra admin center → Enterprise applications → <project>-dev-ai-rag → Users and groups: add your group.
GROUP=$(az ad group show -g "Finance" --query id -o tsv)
az storage blob upload --auth-mode login --blob-url "$(terraform output -raw documents_url)/expenses.md" \
  -f expenses.md --metadata allowed_groups="$GROUP"

TOKEN=$(az account get-access-token --scope "$(terraform output -raw api_scope)" --query accessToken -o tsv)
curl -s "$(terraform output -raw orchestrator_url)/ask" -H "authorization: Bearer $TOKEN" \
  -H 'content-type: application/json' -d '{"question":"What is the meal allowance?"}'
```

`prod` differs only in sizes and protections: model capacity, two AI Search replicas, two to ten orchestrator
replicas, a zone-redundant environment, an internal load balancer, ZRS documents with 30-day recovery, 365-day
log retention and a delete lock on the resource group.

## Checks

```bash
../../../scripts/check.sh architectures/ai-rag/azure   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with mocked `azurerm` and `azuread` providers: names and length limits, no keys
on Foundry, AI Search, Storage and Application Insights, private endpoints and deny-by-default firewalls, TLS and
customer-managed encryption of the documents, the role set of each identity (the orchestrator cannot read
documents or write the index; index roles scoped to the index), Content Safety on prompt and completion with
Prompt Shields, pinned model versions, prompt logging off by default, group claims in tokens, production
protections and input validation are verified without a subscription.
