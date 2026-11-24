# Web application on Google Cloud

A global external Application Load Balancer is the single public entry point: it serves the SPA from a Cloud
Storage bucket through Cloud CDN and sends `/api/*` through Cloud Armor to a Cloud Run service. The API reaches
Cloud SQL for PostgreSQL (private IP, IAM login) and Memorystore for Valkey (Private Service Connect, TLS, IAM
login) through Direct VPC egress, and reads its one secret from Secret Manager.

```
browser ──HTTPS──▶ global external ALB (static IP, managed cert, TLS ≥ 1.2)
                    ├── /*      ──▶ backend bucket + Cloud CDN ──▶ GCS bucket "spa"
                    └── /api/*  ──▶ Cloud Armor (OWASP rules, per-IP rate ban, adaptive protection)
                                      └─▶ serverless NEG ──▶ Cloud Run "api" (own service account,
                                                              ingress: load balancer only)
                                                               │ Direct VPC egress (private ranges)
                              ┌────────────────────────────────┴───────────────────┐
                              ▼                                                    ▼
          Cloud SQL PostgreSQL 18 (Private Service Access,        Memorystore for Valkey (PSC endpoint,
          no public IP, TLS only, IAM database auth)             TLS, IAM auth)
                                                   Secret Manager ◀── API reads APP_SECRET_KEY
```

## What gets created

| File | Resources |
|---|---|
| `stack/network.tf` | VPC with two subnets (Cloud Run egress, PSC endpoints) with flow logs and Private Google Access, Private Service Access range and peering, the Memorystore service connection policy, a logged deny-all ingress rule |
| `stack/frontend.tf` | SPA bucket (uniform access, versioned, website fallback to `index.html`), public read on its objects, backend bucket with Cloud CDN and security headers |
| `stack/api.tf` | Cloud Run v2 service (load-balancer-only ingress, `run.app` URL disabled, Direct VPC egress, secret env), serverless NEG, backend service with logging and the Cloud Armor policy |
| `stack/lb.tf` | Global IP, URL map (`/api/*` → API, rest → SPA); with `domain`: managed certificate, TLS policy, HTTPS proxy and an HTTP→HTTPS redirect; without: HTTP only |
| `stack/waf.tf` | Cloud Armor policy: nine OWASP preconfigured WAF rules, Log4j (`cve-canary`), per-IP rate-based ban, adaptive protection |
| `stack/data.tf` | Cloud SQL PostgreSQL 18 (private IP only, `ENCRYPTED_ONLY`, IAM auth flag, PITR, audit flags), database `app`, IAM users; Memorystore for Valkey 8 (cluster disabled, TLS, IAM auth, PSC endpoint) |
| `stack/secrets.tf` | Secret `app-secret-key`, value generated ephemerally and stored with `secret_data_wo` |
| `stack/iam.tf` | API service account; `cloudsql.client` + `cloudsql.instanceUser` conditioned to this instance, `memorystore.dbConnectionUser`, accessor on its secret only |

## Choices

- **Load balancer, not Firebase Hosting or API Gateway.** One IP and one certificate for the SPA and the API,
  same origin (no CORS), Cloud CDN for the static files and Cloud Armor in front of the API.
- **No domain, no HTTPS.** A Google-managed certificate needs a domain whose A record points to the load balancer.
  With `domain = ""` (default in `dev`) the stack serves plain HTTP on the IP so it can be tried without DNS; never
  use it with real data. The `prod` root refuses an empty domain. The certificate turns `ACTIVE` some minutes
  (up to an hour) after DNS resolves to `load_balancer_ip`.
- **Public bucket objects.** Backend buckets read objects anonymously, so the SPA bucket grants `allUsers` object
  read. The files are public anyway, but they can also be fetched at `storage.googleapis.com` bypassing the CDN;
  upload only the build output. Organisations with the *domain restricted sharing* policy need an exception for
  this bucket. Unknown paths return `index.html` (status 404) so client-side routes work.
- **Cloud Armor on the API only.** WAF rules evaluate requests that reach a backend service; the SPA is cached
  static content. An edge security policy (IP/geo rules at the CDN) on the backend bucket is left out: add one when
  you have a block list. WAF rules run at sensitivity 1 to avoid false positives; tune exclusions on real traffic
  before raising it.
- **Ingress limited to the load balancer, invoker check off.** Browsers cannot present a Google identity, so the
  choice is `allUsers` as invoker or `invoker_iam_disabled`; with load-balancer-only ingress and the `run.app` URL
  disabled the latter is clearer. Requests from inside this VPC can still reach the service.
- **Direct VPC egress, `PRIVATE_RANGES_ONLY`.** No Serverless VPC Access connector to size and pay for. Only
  private ranges (Cloud SQL, Valkey) go through the VPC; Google APIs and the internet use Cloud Run's own path, so
  no Cloud NAT. Switch to `ALL_TRAFFIC` + Cloud NAT if outbound traffic needs a fixed IP.
- **No database passwords.** The API logs in as its service account (`CLOUD_IAM_SERVICE_ACCOUNT` user, OAuth token
  as password, e.g. with the Cloud SQL Python/Java/Go connector and `enable_iam_auth`); admins log in as
  `CLOUD_IAM_USER` with `cloudsqlsuperuser`. No `root_password` is set, so the built-in `postgres` user has no
  password, and nothing secret about the database is in the state. TLS is required (`ENCRYPTED_ONLY`); client
  certificates are not, because identity comes from IAM (checkov `CKV_GCP_6` skipped for that reason).
- **Memorystore for Valkey, not Memorystore for Redis.** `google_memorystore_instance` (provider 8.x) supports
  Valkey in cluster-disabled mode with IAM auth and in-transit TLS, through PSC endpoints created by a service
  connection policy, with no peering range to reserve. The server CA is in the instance's `managed_server_ca`.
- **Project-level IAM, narrowed.** Cloud SQL and Memorystore have no instance-level IAM resources. Cloud SQL roles
  carry a condition on this instance; `memorystore.dbConnectionUser` is project-wide (one cache per project). The
  apply identity therefore needs `resourcemanager.projectIamAdmin`; restrict it in `architectures/iam-keyless-ci`
  with a condition on `iam.googleapis.com/modifiedGrantsByRole` so it can grant only these three roles.
- **APIs are enabled outside the stack.** Enabling services needs `serviceusage.serviceUsageAdmin` and disabling
  them on destroy breaks other stacks in the project; enable them once (see Deploy).
- **Google-managed encryption keys.** Cloud SQL, Memorystore, the bucket and the secret can use CMEK
  (`encryption_key_name`, `kms_key`, `customer_managed_encryption`); left out to keep the stack small. Add a Cloud
  KMS key ring when a policy requires keys you control.
- **CI owns the image.** `api_image` is used for the first deployment only; `ignore_changes` on the image, `client`
  and `client_version` keeps `gcloud run deploy` from being rolled back by the next `terraform apply`.
- **Left out:** database migrations (run them as a Cloud Run job with the same image, service account and VPC
  egress), Cloud SQL read replicas, Valkey persistence and backups (it is a cache), uptime checks and alerting
  policies, Cloud Armor bot management / reCAPTCHA, IPv6 on the load balancer, Binary Authorization.

## What drives the cost

Cloud SQL instance hours (doubled with `db_high_availability`) and its storage, the Valkey node(s) (charged per
node-hour, replicas included), Cloud Run CPU and memory while handling requests (plus always-on instances in
prod), load balancer forwarding rules and data processed, Cloud CDN egress, and the Cloud Armor policy (per
policy, per rule and per million requests). With no traffic `dev` costs roughly the database plus the cache node
plus the forwarding rule.

## Deploy

Prerequisites: Terraform ≥ 1.11, a Google Cloud project, and either your own credentials or the CI identity
created by `architectures/iam-keyless-ci/gcp`. Enable the APIs once:

```bash
gcloud services enable compute.googleapis.com run.googleapis.com sqladmin.googleapis.com \
  servicenetworking.googleapis.com memorystore.googleapis.com networkconnectivity.googleapis.com \
  secretmanager.googleapis.com iam.googleapis.com cloudresourcemanager.googleapis.com --project <project-id>
```

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # set gcp_project_id (and domain, db_admin_iam_users)
terraform init -backend-config=bucket=<state-bucket>
terraform plan -out tfplan
terraform apply tfplan

# SPA: upload the build; index.html must not be cached so a new build shows at once
gcloud storage rsync --recursive --delete-unmatched-destination-objects dist "gs://$(terraform output -raw spa_bucket)"
gcloud storage objects update "gs://$(terraform output -raw spa_bucket)/index.html" --cache-control=no-cache

# API: CI deploys new images
gcloud run deploy "$(terraform output -raw api_service)" --image <region>-docker.pkg.dev/<project>/<repo>/api:<sha> --region <region>

curl -s "$(terraform output -raw url)/api/"
```

Once, as one of `db_admin_iam_users` (Cloud SQL Auth Proxy with `--private-ip --auto-iam-authn` from a host
that can reach the VPC), let the API own its schema and turn on pgAudit:

```sql
CREATE EXTENSION IF NOT EXISTS pgaudit;
GRANT ALL ON DATABASE app TO "<api_service_account without .gserviceaccount.com>";
ALTER SCHEMA public OWNER TO "<api_service_account without .gserviceaccount.com>";
```

If the API image lives in Artifact Registry in another project, grant the Cloud Run service agent
(`service-<project-number>@serverless-robot-prod.iam.gserviceaccount.com`) `artifactregistry.reader` there.

`prod` differs only in sizes and protections: a domain is required, one warm instance and up to 20, a regional
(high-availability) database with 30 backups, a `HIGHMEM_MEDIUM` cache node with a replica, and deletion
protection on the database, cache and service (the bucket is no longer force-destroyed).

## Checks

```bash
../../../scripts/check.sh architectures/web-app/gcp   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked Google provider: names, load-balancer-only ingress and Direct
VPC egress, private IP + TLS + IAM auth on the database, TLS + IAM auth on the cache, HTTP-only without a domain,
HTTPS redirect and TLS 1.2 with one, the Cloud Armor rules and input validation are verified without a project.
