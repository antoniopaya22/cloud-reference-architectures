# Production AI with RAG on Google Cloud

A Cloud Run orchestrator answers questions from your own documents: it runs the question through Model Armor,
embeds it with a Vertex AI embedding model, retrieves the top-k chunks the caller may see from Cloud SQL for
PostgreSQL with pgvector (private IP, IAM login), asks Gemini on Vertex AI, runs the answer through Model Armor
again and sends the spans to Cloud Trace. Documents land in a CMEK bucket; every change starts a Cloud Run job
that chunks, embeds and writes them with the document's groups.

Vertex AI is part of **Gemini Enterprise Agent Platform** since April 2026; the APIs (`aiplatform.googleapis.com`),
IAM permissions and Terraform resources keep the Vertex AI names used here.

```
front end (validates the user, sets X-Caller-Groups) ──ID token──▶ Cloud Run "orchestrator" (run.invoker: front end only)
                                                                    │ own service account, no keys
  ┌──────────────────────┬────────────────────┬──────────────────────┼───────────────────────┐
  ▼                      ▼                    ▼                      ▼ Direct VPC egress     ▼
Model Armor template   Vertex AI          Vertex AI             Cloud SQL PostgreSQL 18     Cloud Trace
(input and output)     embedding model    Gemini (answer)       + pgvector, private IP,
                                                                 IAM auth, CMEK, SELECT only
                                                                       ▲ INSERT/DELETE
docs bucket (CMEK) ──object events──▶ Eventarc ──▶ Workflows ──▶ Cloud Run job "ingest"
 metadata allowed-groups                                          (reads bucket, embeds, writes chunks)
```

## What gets created

| File | Resources |
|---|---|
| `stack/network.tf` | VPC with one subnet for Cloud Run Direct VPC egress (flow logs, Private Google Access), Private Service Access range and peering for Cloud SQL, a logged deny-all ingress rule |
| `stack/kms.tf` | Key ring and key (90-day rotation); encrypter/decrypter for the Cloud SQL and Cloud Storage service agents |
| `stack/storage.tf` | Documents bucket (CMEK, versioned, uniform access, public access prevented, old versions purged); Artifact Registry repository for both images (immutable tags, cleanup policies) |
| `stack/data.tf` | Cloud SQL PostgreSQL 18 (private IP only, `ENCRYPTED_ONLY`, connectors required, IAM auth, CMEK, PITR, audit flags), database `rag`, IAM users for both workloads and the admins |
| `stack/guardrails.tf` | Model Armor template: prompt injection and jailbreak, sensitive data (SDP basic), malicious URLs, four responsible-AI filters, inspect-and-block; sanitize logging follows `log_prompts` |
| `stack/orchestrator.tf` | Cloud Run service (own service account, Direct VPC egress, scaling bounds, settings only in env), `run.invoker` for `invoker_members` only |
| `stack/ingest.tf` | Cloud Run job, workflow that starts it with the object as arguments, four Eventarc triggers (finalized, metadataUpdated, archived, deleted) on the bucket |
| `stack/iam.tf` | Service accounts for the orchestrator, ingestion, workflow and trigger; custom role with only `aiplatform.endpoints.predict`; `modelarmor.user` and `cloudtrace.agent` for the orchestrator; Cloud SQL roles conditioned to the instance; bucket read for ingestion only |
| `src/orchestrator/` | FastAPI app: `GET /healthz`, `POST /ask` |
| `src/ingest/` | Job: one object (event) or the whole bucket (no arguments) |
| `src/db/schema.sql` | pgvector table, HNSW and GIN indexes, per-workload grants |

## Choices

- **Cloud SQL with pgvector, not Vertex AI Vector Search.** The diagram shows Vector Search (the "dedicated search"
  tier); this stack implements the minimum tier: Vector Search bills per deployed node even with no queries, while
  pgvector keeps text, vector and permissions in one row, so the permission filter goes inside the query
  (`allowed_groups && $groups`) with HNSW iterative scans (pgvector ≥ 0.8) so the top-k is not left short. Move to
  Vector Search (with token restricts for groups) or AlloyDB (ScaNN index, more memory) when your evaluation shows
  PostgreSQL is the bottleneck. **Vertex AI RAG Engine** is the managed alternative to the whole ingestion path,
  at the cost of control over chunking.
- **Private Service Access, not Private Service Connect.** One peered range, reachable from Direct VPC egress with
  no endpoint to manage. PSC fits when several VPCs or projects must reach the instance.
- **No database passwords, and least privilege in two layers.** Each workload logs in as its service account
  (`CLOUD_IAM_SERVICE_ACCOUNT`, OAuth token as password, through the Cloud SQL Python connector);
  `connector_enforcement = REQUIRED` rejects anything else. IAM only lets them connect; `schema.sql` gives the
  orchestrator `SELECT` and ingestion `SELECT/INSERT/UPDATE/DELETE` on `rag.chunks`.
- **Model access cannot be narrowed to one model with IAM.** Calling any publisher model needs
  `aiplatform.endpoints.predict` on the project. The stack uses a custom role with that permission alone instead of
  `roles/aiplatform.user` (which can also manage endpoints, datasets and jobs). To limit *which* models the project
  may call, use the Model Garden organisation policy (`constraints/vertexai.allowedModels`) at the folder or
  project; it needs org-policy rights the deploy identity should not have, so it is not in this stack.
- **Who the caller is.** Cloud Run checks the caller's Google identity against `roles/run.invoker` before the
  request reaches the container, and only `invoker_members` hold it: your front end (a BFF or chat app) that signs
  in the user with your IdP, reads their groups from the validated token and sets `X-Caller-Groups`. End users
  cannot call the orchestrator directly, so they cannot forge the header. Requests without the header get 401;
  an empty list retrieves nothing. Alternative: IAP on Cloud Run plus a group lookup in Cloud Identity (IAP
  passes the user's e-mail, not their groups).
- **Guardrails both ways with Model Armor.** `sanitizeUserPrompt` before retrieval (injection, jailbreak,
  sensitive data, harmful content) and `sanitizeModelResponse` before answering (sensitive data leaked from a
  document, malicious URLs, harmful content). The template is model-agnostic. Retrieved chunks are not
  sanitized separately (one more call per question); the system prompt treats them as data and the output check
  catches what an indirect injection would most likely produce. Sanitize the context too if your documents come
  from untrusted sources. Business rules ("never quote prices") are your code and tests.
- **Ingestion: Eventarc → Workflows → Cloud Run job.** Eventarc cannot start a job directly; a two-step workflow
  passes the object name as job arguments. A versioned bucket reports a delete as `archived`, so the job checks
  whether a live version still exists before removing chunks. Removing the `allowed-groups` metadata removes
  the document from the index. Run the job without arguments for the initial load or after changing the embedding
  model (re-index everything). For large bursts, replace per-event runs with a scheduled full sync with parallel
  tasks.
- **Private by construction.** Nothing has a public IP; Cloud SQL is reached only from the Cloud Run subnet.
  `PRIVATE_RANGES_ONLY` egress sends Vertex AI and Model Armor calls over Cloud Run's own path, so no Cloud NAT.
  With VPC Service Controls, put Vertex AI, Model Armor, Cloud SQL and Storage in the same perimeter.
- **CMEK on data.** Documents and the database (which holds copies of the documents) use the stack key. The image
  repository, the workflow (object names only) and the Model Armor template have no data to protect.
- **Privacy: prompt logging is opt-in.** With `log_prompts = false` (default) spans record only sizes, model and
  token counts, Model Armor does not log the inspected text, and Cloud SQL does not log statements. Turning it on
  needs a legal basis and a retention plan for Cloud Trace and Cloud Logging.
- **Images are deployed by CI.** The first apply uses Google's sample images so Cloud Run can be created;
  `ignore_changes` keeps `gcloud run deploy` / `gcloud run jobs deploy` from being rolled back.
- **APIs are enabled outside the stack** (see Deploy): disabling them on destroy would break other stacks.
- **Left out:** evaluation runs (Vertex AI Gen AI evaluation service or Langfuse on a dataset of questions),
  reranking (Vertex AI ranking API), semantic cache, hybrid keyword search (`tsvector` in the same table), OCR for
  PDFs (Document AI), Binary Authorization, alerting.

## What drives the cost

Tokens: every question pays the embedding, the context (top-k × chunk size) as input tokens and the answer as
output tokens, so `top_k` and chunk size are cost settings. Model Armor bills per volume of text sanitized (twice
per question). Then the Cloud SQL instance hours (doubled with high availability) and storage, Cloud Run CPU and
memory while serving (plus the warm instance in prod), job runs per document change, and a few cents per key
version. With no traffic `dev` costs roughly the database instance.

## Deploy

Prerequisites: Terraform ≥ 1.11, a Google Cloud project, `gcloud`, and your own credentials or the CI identity
from `architectures/iam-keyless-ci/gcp` (it also needs `iam.roleAdmin` for the custom role and
`resourcemanager.projectIamAdmin`). Check that the chosen Gemini and embedding models, and Model Armor, are
available in your region. Once per project:

```bash
gcloud services enable aiplatform.googleapis.com modelarmor.googleapis.com run.googleapis.com \
  sqladmin.googleapis.com servicenetworking.googleapis.com compute.googleapis.com cloudkms.googleapis.com \
  artifactregistry.googleapis.com eventarc.googleapis.com workflows.googleapis.com workflowexecutions.googleapis.com \
  pubsub.googleapis.com cloudtrace.googleapis.com iam.googleapis.com --project <project-id>
gcloud beta services identity create --service=sqladmin.googleapis.com --project <project-id>   # Cloud SQL CMEK
```

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # gcp_project_id, invoker_members, db_admin_iam_users
terraform init -backend-config=bucket=<state-bucket>
terraform plan -out tfplan
terraform apply tfplan

# Schema and grants, once, as an admin (see the header of src/db/schema.sql for the psql command)

# Images
repo=$(terraform output -raw image_repository)
gcloud builds submit ../../src/orchestrator --tag "$repo/orchestrator:v1"
gcloud builds submit ../../src/ingest --tag "$repo/ingest:v1"
gcloud run deploy "$(terraform output -raw orchestrator_service)" --image "$repo/orchestrator:v1" --region europe-west1
gcloud run jobs deploy "$(terraform output -raw ingest_job)" --image "$repo/ingest:v1" --region europe-west1

# A document visible to one group
gcloud storage cp handbook.md "gs://$(terraform output -raw docs_bucket)/" --custom-metadata=allowed-groups=hr,staff

# Ask as the front end would (your identity must be in invoker_members to try this)
curl -s "$(terraform output -raw orchestrator_url)/ask" -H "Authorization: Bearer $(gcloud auth print-identity-token)" \
  -H 'X-Caller-Groups: staff' -H 'content-type: application/json' -d '{"question":"How many days of holiday do I have?"}'
```

`prod` differs only in sizes and protections: one warm instance and up to 20, a regional (high-availability)
database with more memory, 30 backups, 90 days of old document versions and deletion protection.

## Checks

```bash
../../../scripts/check.sh architectures/ai-rag/gcp   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked Google provider: names and service account lengths, private IP,
TLS through connectors and IAM login on the database, CMEK on the bucket and database, key rotation, the custom
model role and the other least-privilege bindings, the Model Armor filters, prompt logging off by default, the
event-driven ingestion path, the non-public orchestrator and input validation are verified without a project.
