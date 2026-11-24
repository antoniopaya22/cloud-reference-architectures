# Serverless API on GCP

Cloud Run functions (2nd gen, Python 3.13) → Firestore (Native mode), exposed directly on the function's Cloud Run
URL, with one customer-managed Cloud KMS key for the database and the source bucket.

```
client ──HTTPS──▶ Cloud Run function "api" ──▶ Firestore database "<project>-<env>-items"
                   │ max instances × concurrency   │ own service account     │ PITR, CMEK
                   │ request logs, Cloud Trace      └─ roles/datastore.user on this database only
                   └──────────────▶ Cloud Logging (JSON from stdout)
```

## What gets created

| File | Resources |
|---|---|
| `stack/api.tf` | Public `run.invoker` binding on the function's Cloud Run service |
| `stack/function.tf` | Function (build + service config) packaged from `src/`, source bucket (CMEK, versioned, expiring), Artifact Registry repository for its images with cleanup policies |
| `stack/data.tf` | Firestore Native database: point-in-time recovery, delete protection per environment, encrypted with the stack key |
| `stack/iam.tf` | Runtime service account with `roles/datastore.user` conditioned on this database; build service account limited to the source bucket, the image repository and log writing |
| `stack/kms.tf` | Key ring and key in the stack's region, 90-day rotation; encrypter/decrypter for the Firestore and Cloud Storage service agents |
| `stack/main.tf` | Required APIs (left enabled on destroy) |
| `src/` | Function code: `GET /items`, `POST /items`, `GET /items/{id}` |

## Choices

- **Cloud Run URL, not API Gateway.** API Gateway resources exist only in the `google-beta` provider, take an
  OpenAPI 2.0 document, add a per-call charge, and their rate limits only work with API keys. The function's Cloud
  Run service already gives a managed HTTPS endpoint, request logs and traces. When you need per-client rate
  limits or a WAF, put a global external Application Load Balancer with a serverless NEG and Cloud Armor
  rate-based rules in front, and set ingress to `internal-and-cloud-load-balancing`.
- **Max instances as the fuse.** `function_max_instances × function_concurrency` caps concurrent requests; beyond
  it Cloud Run queues briefly and then answers 429. It protects Firestore, downstream services and the bill.
- **Dedicated identities.** The function runs as its own service account with `roles/datastore.user` and an IAM
  condition that limits it to this stack's database. Builds run as a dedicated service account instead of the
  default compute account.
- **Cloud Run functions, not a Cloud Run service.** Terraform uploads `src/` and Cloud Build builds it, so the stack
  deploys the code like the AWS one does, with no container pipeline to run first.
- **Firestore database of its own.** A named database (not `(default)`) can carry its own CMEK, PITR and delete
  protection, and the IAM condition can point at it.
- **CMEK where it protects data.** The database and the source bucket use the stack key; the key rotates every
  90 days (software protection level: every old version stays billable). The function image repository and Cloud
  Logging stay on Google-managed keys: CMEK on Artifact Registry needs its service agent created with
  `gcloud beta`, and CMEK for logs is an organisation or project-wide Cloud Logging setting, not a stack resource.
- **Logs and traces.** The function writes one JSON object per line, which Cloud Logging parses into structured
  entries; Cloud Run sends request traces to Cloud Trace. Log retention is the project's `_Default` bucket (30
  days); route this function's logs to a bucket with longer retention with a log sink if you need it.
- **Public on purpose.** The sample has no authentication so it can be tried right away. Before real data, require
  an identity (remove the `allUsers` binding and use IAM, or put Identity-Aware Proxy or the load balancer above
  in front). Organisations with the `iam.allowedPolicyMemberDomains` policy block `allUsers`.

## What drives the cost

Function requests, vCPU-seconds and GiB-seconds, Cloud Build minutes when the code changes, Firestore document
reads, writes and storage (the free tier applies only to the `(default)` database), log ingestion above the free
allotment, and a few cents per month per key version. With no traffic the stack costs close to nothing.

## Deploy

Prerequisites: Terraform ≥ 1.11, a GCP project with billing, `gcloud`, and an identity that can apply it (your own
or the CI identity from `architectures/iam-keyless-ci/gcp`) with permission to enable services, create service
accounts, project IAM bindings, KMS keys, buckets, Artifact Registry repositories, Firestore databases and
functions, and `iam.serviceAccountUser` on the two service accounts the stack creates.

Firestore encrypts with the key through its service agent, which Terraform's GA provider cannot create. Create it
once per project before the first apply:

```bash
gcloud beta services identity create --service=firestore.googleapis.com --project=<project-id>
```

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # set gcp_project_id
terraform init -backend-config=bucket=<state-bucket>
terraform plan -out tfplan
terraform apply tfplan

curl -s -X POST "$(terraform output -raw api_url)/items" -H 'content-type: application/json' -d '{"name":"first"}'
curl -s "$(terraform output -raw api_url)/items"
```

`prod` differs only in sizes and protections: more memory, instances and concurrency, and delete protection on
the database.

## Checks

```bash
../../../scripts/check.sh architectures/serverless-api/gcp   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked Google provider: names (including the 30-character service
account limit), Native mode, PITR, CMEK, the instance cap, scale to zero, the conditioned `datastore.user` grant,
key rotation, the private source bucket, production delete protection and input validation are verified without
a project.
