# Serverless API on AWS

API Gateway (HTTP API) → Lambda (Python 3.13, arm64) → DynamoDB (on-demand), with one customer-managed KMS key
for the table and the logs.

```
client ──HTTPS──▶ API Gateway HTTP API ──▶ Lambda "api" ──▶ DynamoDB "items"
                   │ throttling, access logs   │ own IAM role, X-Ray      │ PITR, KMS
                   └──────────────▶ CloudWatch Logs (KMS) ◀──────────────┘
```

## What gets created

| File | Resources |
|---|---|
| `stack/api.tf` | HTTP API, `$default` stage with throttling and JSON access logs, three routes, invoke permission |
| `stack/function.tf` | Lambda function packaged from `src/`, its log group |
| `stack/data.tf` | DynamoDB table: on-demand, point-in-time recovery, encrypted with the stack key |
| `stack/iam.tf` | Function role: `GetItem`/`PutItem`/`Scan` on this table, its own log group, X-Ray |
| `stack/kms.tf` | Stack key with yearly rotation, usable by CloudWatch Logs for this stack's log groups |

## Choices

- **HTTP API, not REST API.** Cheaper and lower latency; pick REST API only if you need usage plans, API keys,
  request validation or AWS WAF directly on the API (otherwise put CloudFront + WAF in front).
- **arm64.** Graviton is cheaper per GB-second and as fast or faster for Python.
- **Reserved concurrency as a fuse.** It caps how much the function can scale, which protects the table,
  downstream services and the bill from a traffic spike or a retry storm.
- **On-demand capacity.** No capacity planning and it scales to zero. Switch to provisioned capacity with
  auto scaling only when traffic is steady and you have measured the saving.
- **No VPC.** The function only talks to AWS APIs. Putting it in a VPC would need NAT or VPC endpoints for
  nothing in return.
- **Public routes on purpose.** The sample has no authorizer so it can be tried right away. Before real data,
  add a JWT authorizer pointing to your OIDC provider (see `architectures/iam-keyless-ci`).

## What drives the cost

Requests to API Gateway, Lambda duration × memory, DynamoDB read and write request units, log ingestion, and
a fixed monthly fee for the KMS key. With no traffic the stack costs little more than the key.

## Deploy

Prerequisites: Terraform ≥ 1.11, an AWS account, and either your own credentials or the CI role created by
`architectures/iam-keyless-ci/aws`.

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # set aws_account_id
terraform init -backend-config=bucket=<state-bucket>
terraform plan -out tfplan
terraform apply tfplan

curl -s -X POST "$(terraform output -raw api_url)/items" -H 'content-type: application/json' -d '{"name":"first"}'
curl -s "$(terraform output -raw api_url)/items"
```

`prod` differs only in sizes and protections: more memory and concurrency, higher throttling limits,
365-day log retention and deletion protection on the table.

## Checks

```bash
../../../scripts/check.sh architectures/serverless-api/aws   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked AWS provider: names, on-demand billing, PITR, concurrency cap,
tracing, throttling, key rotation and input validation are verified without an account.
