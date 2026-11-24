# Web application on AWS

CloudFront is the single public entry point: it serves the SPA from a private S3 bucket and sends `/api/*` to an
Application Load Balancer in front of an ECS Fargate service. The API reaches Aurora PostgreSQL Serverless v2 and
ElastiCache Serverless for Valkey with IAM authentication, and reads its one application secret from Secrets
Manager. WAF sits in front of CloudFront; one customer-managed KMS key encrypts data, secrets and logs.

```
browser ──HTTPS──▶ CloudFront + WAF (managed rules, per-IP rate limit)
                    ├── /*      ──OAC──▶ S3 "spa" (private, versioned)
                    └── /api/*  ──+X-Origin-Verify──▶ ALB (public subnets; SG: CloudFront prefix list only)
                                                        └─▶ ECS Fargate "api" (private subnets, no public IP,
                                                             task role ≠ execution role)
                                       ┌──────────────────────────┼──────────────────────────┐
                                       ▼                          ▼                          ▼
                     Aurora PostgreSQL Serverless v2   ElastiCache Serverless     VPC endpoints: ECR api/dkr,
                     (IAM auth, RDS-managed master     Valkey (TLS, IAM user)     S3 gateway, Secrets Manager,
                      secret, KMS)                                                CloudWatch Logs — no NAT
```

## What gets created

| File | Resources |
|---|---|
| `stack/network.tf` | VPC over two AZs: public subnets (ALB only) and private subnets (tasks, database, cache), locked default security group, optional single NAT gateway, S3 gateway endpoint, interface endpoints for `ecr.api`, `ecr.dkr`, `secretsmanager`, `logs`, VPC flow logs (rejected traffic) |
| `stack/edge.tf` | CloudFront distribution (S3 origin with OAC, ALB origin with the origin-verify header, managed cache/origin-request/security-headers policies, HTTP/2+3), CloudFront Function for SPA routes, origin-verify value, WAF web ACL in us-east-1 with four AWS managed rule groups and a rate-based rule, WAF logging of blocked/counted requests |
| `stack/spa.tf` | SPA bucket: public access blocked, owner-enforced, versioned with 30-day expiry of old builds, policy that admits only this distribution and denies plain HTTP |
| `stack/alb.tf` | ALB and its security group (CloudFront origin-facing prefix list only), target group, listener with a default 403 and one rule forwarding `/api/*` when the header matches; HTTPS listener (TLS 1.3/1.2 policy) when a certificate is given |
| `stack/api.tf` | ECR pull-through cache rule for ECR Public, ECS cluster with Container Insights, task definition, Fargate service (circuit breaker with rollback, `ignore_changes` on the task definition), CPU target-tracking auto scaling, API security group with explicit egress, application secret |
| `stack/iam.tf` | Execution role (pull image, write its log group, read the injected secret) and task role (`rds-db:connect` as `app`, `elasticache:Connect` as the API user) |
| `stack/data.tf` | Aurora PostgreSQL Serverless v2 cluster (RDS-managed master password, IAM auth, KMS, TLS forced, logs exported) and its instances; ElastiCache Serverless Valkey 8 with an IAM-authenticated user, KMS and usage limits |
| `stack/kms.tf` | Stack key with yearly rotation, usable by CloudWatch Logs for this stack's log groups |

## Choices

- **CloudFront as the only door, ALB kept public but closed.** The ALB security group admits only the
  `com.amazonaws.global.cloudfront.origin-facing` managed prefix list. That list covers every CloudFront
  distribution, including ones other people own, so the listener also requires an `X-Origin-Verify` header that
  only this distribution sends; anything else gets a 403. [CloudFront VPC origins](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-vpc-origins.html)
  can reach an internal ALB with no public subnets at all; prefer them when you do not need the ALB reachable
  for anything else.
- **The origin-verify header is in the state, on purpose.** Neither CloudFront origin headers nor ALB listener
  rule conditions have write-only arguments, so the value cannot be ephemeral: it is a `random_password` stored in
  the (encrypted, access-controlled) state and never output. It guards the path to the ALB, not data. Rotate it
  by changing `origin_verify_rotation`; CloudFront takes a few minutes to propagate, so expect some 403s on `/api`
  during that window (accept both values in the rule for a while if that matters).
- **HTTPS to the origin needs a domain.** The ALB can only present a certificate for a name you own. Set
  `alb_certificate_arn` and `alb_origin_domain_name` (a DNS record pointing at `alb_dns_name`) and CloudFront uses
  HTTPS only, the ALB listens on 443 with `ELBSecurityPolicy-TLS13-1-2-Res-2021-06`. Without them the stack falls
  back to HTTP between CloudFront and the ALB so it can be tried without DNS: do that only in `dev` and never with
  real data. Viewers always use HTTPS. With `aliases` + `cloudfront_certificate_arn` (us-east-1) viewers get
  TLS 1.2 minimum; the default `*.cloudfront.net` certificate does not allow choosing.
- **No NAT gateway by default.** Fargate needs ECR (api + dkr, layers from S3), Secrets Manager and CloudWatch Logs
  to start a task; all four have VPC endpoints here. The default placeholder image comes from ECR Public, which has
  no endpoint, so the stack creates an ECR pull-through cache rule and rewrites `public.ecr.aws/...` images to the
  account's registry: ECR fetches the upstream image, the task pulls it privately. NAT is needed only if the API
  itself calls the internet (third-party APIs, webhooks) or you pull from registries without pull-through support:
  set `nat_gateway = true` (one gateway in one AZ, plus an egress rule for 443). Eight endpoint ENIs (four services ×
  two AZs) cost more per hour than one NAT gateway, but data through them is cheaper and, more importantly,
  nothing in the private subnets has a route to the internet.
- **CI owns the running revision.** CI registers task definitions and updates the service;
  `ignore_changes = [task_definition, desired_count]` keeps `terraform apply` from rolling it back or fighting auto
  scaling. Changes to the task definition in Terraform (environment, sizes) register a new revision but do not
  deploy it: the next CI deploy picks it up, or run `aws ecs update-service --force-new-deployment`.
- **No passwords for the API.** The API connects to PostgreSQL as role `app` with an IAM token (`rds-db:connect`)
  and to Valkey as an IAM-enabled user (`elasticache:Connect`); both are short-lived SigV4 tokens generated by the
  AWS SDK from the task role. The master password is created and rotated by RDS in Secrets Manager
  (`manage_master_user_password`), encrypted with the stack key, and never exists in Terraform; it is for
  migrations and break-glass, not for the API. The only generated secret, `SESSION_SECRET`, comes from an
  ephemeral `random_password` written with `secret_string_wo`, so it never reaches the state; bump
  `app_secret_version` to rotate it.
- **Aurora Serverless v2.** Scales in ACUs and can pause at 0 ACU in `dev`; `prod` keeps a reader in the other AZ
  for fail-over. Pick RDS PostgreSQL on a fixed instance when load is steady and you have measured the saving.
- **ElastiCache Serverless for Valkey.** Always TLS, multi-AZ, no node sizing; `cache_usage_limits` caps storage
  and ECPUs so a runaway client cannot run up the bill. Valkey is cheaper than Redis OSS on ElastiCache.
- **WAF rule groups.** IP reputation, Common Rule Set, Known Bad Inputs (Log4j) and SQLi, plus a per-IP rate limit.
  The Common Rule Set blocks request bodies over 8 KB (`SizeRestrictions_BODY`); override that rule to `count`
  if your API accepts larger uploads.
- **SSE-S3 on the SPA bucket.** The files are public assets; a KMS key would add a key policy for CloudFront and a
  KMS request on every cache miss for nothing.
- **SPA routes at the edge.** A CloudFront Function rewrites paths without a file extension to `/index.html` on the
  default behaviour only, so real 404s from the API are never turned into the SPA shell.
- **Left out:** custom domain/DNS records and certificates (inputs instead), CloudFront and ALB access logs (send
  them to your central log bucket), AWS Backup plans, Enhanced Monitoring, ECS Exec (needs `ssmmessages`
  endpoints), the database migration task, alarms, and the CI identity (`architectures/iam-keyless-ci`).

## What drives the cost

Fixed: the Aurora instances (minimum ACUs; `dev` pauses to 0 when idle), the ALB hour, four interface endpoints ×
two AZs, the ElastiCache Serverless minimum data storage, the WAF web ACL and its rules, the KMS key, and the NAT
gateway if enabled. Variable: Fargate vCPU and memory per task-hour, Aurora ACU-hours and I/O, ECPUs, CloudFront
requests and data transfer, WAF requests, log ingestion. Aurora and the interface endpoints dominate a quiet
environment.

## Deploy

Prerequisites: Terraform ≥ 1.11, an AWS account, and either your own credentials or the CI role created by
`architectures/iam-keyless-ci/aws`.

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # set aws_account_id (and the domain/certificate inputs for prod)
terraform init -backend-config=bucket=<state-bucket>
terraform plan -out tfplan
terraform apply tfplan

# SPA: upload the build and invalidate the shell
aws s3 sync dist "s3://$(terraform output -raw spa_bucket)" --delete
aws cloudfront create-invalidation --distribution-id "$(terraform output -raw cloudfront_distribution_id)" --paths /index.html

curl -sI "$(terraform output -raw url)/"
```

Once, connected with the master secret (`db_master_secret_arn`) from a migration task in the VPC, create the role
the API logs in as:

```sql
CREATE ROLE app WITH LOGIN;
GRANT rds_iam TO app;
GRANT ALL ON DATABASE app TO app;
```

CI deploys the API by registering a new revision of `task_definition_family` with its image and calling
`aws ecs update-service --cluster <ecs_cluster> --service <ecs_service> --task-definition <new-arn>`.

`prod` differs only in sizes and protections: two tasks minimum (one per AZ) up to six, a reader instance and up to
16 ACUs, 14 days of backups, larger cache limits, 365-day log retention and deletion protection on the database
and the ALB (with a final snapshot).

## Checks

```bash
../../../scripts/check.sh architectures/web-app/aws   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with mocked AWS and random providers: names, the CloudFront-only path to the
API (prefix list, origin-verify header, default 403, no public IP), task role ≠ execution role, images pulled
through ECR without NAT, no password in the container environment, RDS-managed master password with IAM auth,
Valkey with IAM auth, NAT as opt-in, HTTPS to the origin when a certificate is given, the us-east-1 web ACL and
input validation are verified without an account.
