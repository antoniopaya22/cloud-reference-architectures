# Production AI with RAG on AWS

API Gateway (JWT) → orchestrator on ECS Fargate → Amazon Bedrock (Guardrails, embeddings, chat model) with
Aurora PostgreSQL Serverless v2 + pgvector as the vector store, and a Lambda function that indexes every document
written to S3. Private subnets only, IAM everywhere (no API keys, no database passwords), one KMS key.

```
user ──JWT──▶ API Gateway HTTP API ──VPC link──▶ ECS Fargate "orchestrator" ──▶ Bedrock: ApplyGuardrail (question)
               │ validates the token,              │ task role, no public IP     ├─▶ Bedrock: embed question
               │ overwrites x-caller-groups        │ OTel → collector sidecar    ├─▶ Aurora pgvector (rag_query, IAM auth)
               └─▶ access logs (no bodies)         └─▶ X-Ray / CloudWatch        └─▶ Bedrock: Converse + guardrail (answer, grounding)

S3 "docs" (KMS, x-amz-meta-allowed-groups) ──event──▶ Lambda "ingest" ──▶ Bedrock: embed chunks
                                                       │ in the VPC          └─▶ Aurora pgvector (rag_ingest, IAM auth)
                                                       └─▶ SQS dead-letter queue (failed documents)
```

## What gets created

| File | Resources |
|---|---|
| `stack/network.tf` | VPC with two private subnets and no internet path; VPC endpoints for S3 (gateway), `bedrock-runtime`, ECR, Logs and X-Ray; flow logs of rejected traffic |
| `stack/api.tf` | HTTP API with a JWT authorizer, `POST /ask` only, VPC link private integration to Cloud Map, throttled stage with access logs |
| `stack/orchestrator.tf` | ECS cluster, Fargate task (orchestrator + ADOT collector sidecar), Cloud Map service (SRV), CPU auto scaling |
| `stack/ingest.tf` | Ingestion Lambda (container image, arm64, in the VPC, reserved concurrency), its dead-letter queue and S3 invoke permission |
| `stack/docs.tf` | Documents bucket: KMS, versioning, TLS-only policy, public access blocked, event notifications to the ingestion function |
| `stack/vectors.tf` | Aurora PostgreSQL Serverless v2 (pgvector), IAM database authentication, RDS-managed master secret, Data API for the schema bootstrap, TLS required |
| `stack/guardrails.tf` | Bedrock guardrail (content filters, prompt attack, PII, profanity, contextual grounding) and a published version; opt-in model invocation logging |
| `stack/registry.tf` | ECR repositories for both images (immutable tags, scan on push, KMS), lifecycle, pull-through cache rule for ECR Public |
| `stack/iam.tf` | Execution role, orchestrator task role and ingestion role, each limited to what it calls |
| `stack/kms.tf` | Stack key with yearly rotation for documents, vectors, guardrail, images, queue and log groups |
| `src/orchestrator/` | The orchestrator (FastAPI, ~150 lines): guardrail → embed → filtered top-k → Converse → guardrail |
| `src/ingest/` | The ingestion handler: chunk, embed, replace the document's rows in one transaction |
| `src/db/` | `schema.sql` (table, HNSW and GIN indexes, the two roles) and `bootstrap.py` that runs it through the Data API |

## Choices

- **The permission filter is in the query.** Each row stores the groups allowed to read its chunk; the orchestrator
  runs `WHERE allowed_groups && <caller groups> ORDER BY embedding <=> <question> LIMIT k` with pgvector 0.8
  iterative index scans, so the top-k is never filled with chunks the caller cannot see. No groups, no rows.
- **Groups come from the token, never from the client.** The JWT authorizer validates the token against your
  identity provider (`jwt_issuer`, `jwt_audience`) and the integration *overwrites* `x-caller-groups` with the
  validated claim. The orchestrator has no public address and its security group only admits the VPC link.
- **Two database roles, no passwords.** Ingestion logs in as `rag_ingest` (read/write), the orchestrator as
  `rag_query` (read only), both with IAM tokens (`rds-db:connect` on exactly that user). The master password is
  managed by RDS in Secrets Manager and only used once to apply the schema through the Data API.
- **Least-privilege model access.** `bedrock:InvokeModel` is scoped to the embedding model and to the chat model's
  inference profile (plus the underlying model only *through* that profile, via `bedrock:InferenceProfileArn`).
  The orchestrator cannot read the documents bucket; ingestion cannot call the chat model or the guardrail.
- **Guardrails twice.** `ApplyGuardrail` screens the question first (prompt attacks, content filters, credentials)
  before paying for retrieval; the same guardrail runs on the `Converse` call, where it masks personal data in the
  answer and blocks answers that are not grounded in the retrieved chunks (contextual grounding). Retrieved chunks
  are passed as grounding sources, not instructions; if your sources are untrusted (web pages, e-mails), also run
  `ApplyGuardrail` on chunks at ingestion time to catch indirect prompt injection once per chunk.
- **Prompts are not logged by default.** Spans carry model, token counts, top-k and chunk counts, not text; access
  logs carry no bodies; the database does not log statements. `log_prompts = true` adds the question and answer to
  the spans and turns on Bedrock model invocation logging, which is **one setting per account and region**.
- **No load balancer, no NAT.** API Gateway reaches the tasks through a VPC link and Cloud Map, so there is no ALB
  fixed cost; everything the workloads call has a VPC endpoint. The ADOT collector comes through the ECR Public
  pull-through cache.
- **Aurora Serverless v2 rather than a dedicated search engine.** Text, vectors, permissions and metadata in one
  transactional query, scaling to zero in dev (`db_min_acu = 0`; the first question after a pause waits ~15 s).
  Add `tsvector` / `pg_trgm` columns for hybrid search when names and codes matter. The managed alternative is
  **Bedrock Knowledge Bases** with S3 Vectors or OpenSearch Serverless as the store: no ingestion code, but less
  control over chunking and the permission filter is metadata filtering you must pass on every query.
- **Lambda for ingestion, one document per event.** Fine for documents written one by one; for the initial bulk
  load or documents that need OCR, use Step Functions or ECS tasks. Reserved concurrency caps database connections
  and embedding throughput; events that keep failing land in the dead-letter queue.
- **Model ids are variables.** Defaults: `anthropic.claude-opus-5-5` through the `eu` cross-region inference
  profile, and Titan Text Embeddings V2 (1024 dimensions). The embedding request body in the code is Titan's;
  changing the embedding model means changing that body and re-indexing everything.
- **Dev ≈ "All in PostgreSQL + managed API" minimum tier** (one task, database pauses); **prod** adds a second
  task, a reader in another AZ, a database that never pauses, longer retention and deletion protection.

## What drives the cost

Tokens first: input tokens (question + top-k chunks + system prompt) and output tokens of the chat model on every
question, so `top_k` and chunk size are cost settings. Then Bedrock Guardrails per text unit and policy (twice per
question), embeddings (cheap per question, noticeable on a bulk load), and the fixed part: five interface
endpoints in two AZs (the largest fixed item, roughly $70–80/month), Fargate tasks, Aurora capacity (storage only
while paused in dev) and the KMS key. API Gateway, Lambda and logs are small at internal-assistant volumes.

## Deploy

Prerequisites: Terraform ≥ 1.11, Docker with buildx, an AWS account with access enabled for the chat and
embedding models in the region, an OIDC identity provider whose access tokens carry a `groups` claim, and either
your own credentials or the CI role from `architectures/iam-keyless-ci/aws`.

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars        # account, jwt_issuer, jwt_audience
terraform init -backend-config=bucket=<state-bucket>

# 1. Repositories first, then the images (Lambda checks that its image exists).
terraform apply -target=module.stack.aws_ecr_repository.app
aws ecr get-login-password | docker login --username AWS --password-stdin "$(terraform output -json repository_urls | jq -r .orchestrator | cut -d/ -f1)"
docker buildx build --platform linux/arm64 --provenance=false -t "$(terraform output -json repository_urls | jq -r .orchestrator):0.1.0" --push ../../src/orchestrator
docker buildx build --platform linux/arm64 --provenance=false -t "$(terraform output -json repository_urls | jq -r .ingest):0.1.0" --push ../../src/ingest

# 2. Everything else, then the schema (once).
terraform apply
python3 ../../src/db/bootstrap.py "$(terraform output -raw db_cluster_arn)" "$(terraform output -raw db_master_secret_arn)"

# 3. A document only members of grp-hr may see, and a question.
aws s3 cp handbook.md "s3://$(terraform output -raw docs_bucket)/handbook.md" --metadata allowed-groups=grp-hr
curl -s -X POST "$(terraform output -raw api_url)/ask" -H "authorization: Bearer $TOKEN" \
  -H 'content-type: application/json' -d '{"question":"How many days of holiday do I have?"}'
```

New image versions: build and push a new tag, set `orchestrator_image_tag` / `ingest_image_tag`, apply.
Objects without `allowed-groups` metadata are not indexed; changing the metadata (`aws s3 cp` onto itself with
`--metadata-directive REPLACE`) re-indexes the document; deleting it removes its chunks.

## Checks

```bash
../../../scripts/check.sh architectures/ai-rag/aws   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked AWS provider: private network and database, JWT on the only
route and the overwritten groups header, least-privilege policies of both workloads, encryption with the stack
key, guardrail filters and grounding, prompt logging off by default, permissions boundary on every role and input
validation.
