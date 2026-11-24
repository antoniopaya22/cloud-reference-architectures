# Web app on Azure

Front Door Premium (WAF) → SPA from a storage static website and `/api/*` to a Container App → PostgreSQL
Flexible Server and Azure Managed Redis, with secrets in Key Vault. Front Door is the only public endpoint:
both origins are reached through Private Link, and nothing holds a database or cache password.

```
                         ┌───────────────── Front Door Premium + WAF (managed rules, rate limit) ─────────────────┐
client ──HTTPS──▶        │  /*  ──Private Link (web)──▶ Storage static website ($web)                             │
                         │  /api/* ──Private Link (managedEnvironments)──▶ Container Apps environment             │
                         └────────────────────────────────────────────────────────────────────────────────────────┘
VNet ┌ apps subnet ─────────────── Container App "api" (user-assigned identity) ───────────────────────────────┐
     │                                   │ Entra token            │ Entra token            │ secret reference  │
     ├ postgres subnet (delegated) ──▶ PostgreSQL Flexible Server  │                        │                   │
     └ private-endpoints subnet ─────────────────────────────▶ Managed Redis (TLS) ──▶ Key Vault (RBAC) ────────┘
                                  private DNS zones linked to the VNet · logs to Log Analytics
```

## What gets created

| File | Resources |
|---|---|
| `stack/main.tf` | Resource group, optional `CanNotDelete` lock, Log Analytics workspace, derived names |
| `stack/network.tf` | VNet with three subnets (apps, delegated postgres, private endpoints), one NSG each, private DNS zones for PostgreSQL, Key Vault and Redis linked to the VNet |
| `stack/frontdoor.tf` | Front Door Premium profile and endpoint, SPA and API origin groups with Private Link origins, routes `/*` (cached, compressed) and `/api/*` (not cached), WAF policy (Default Rule Set 2.1, Bot Manager 1.1, per-IP rate limit on `/api/`), security policy, access and WAF logs |
| `stack/spa.tf` | Storage account (Entra ID only, TLS 1.2, firewall deny by default, versioning and soft delete) with static website |
| `stack/api.tf` | Container Apps environment (workload profiles, VNet-integrated, public network access disabled, mTLS between apps) and the API container app with probes and HTTP scaling |
| `stack/identity.tf` | The API's user-assigned identity, Key Vault Secrets User on the vault, Redis access policy assignment, optional data roles for the deployer |
| `stack/data.tf` | PostgreSQL Flexible Server with private access and Entra-only auth, TLS 1.3, `app` database, Entra administrators; Azure Managed Redis with access keys disabled, TLS, private endpoint |
| `stack/secrets.tf` | Key Vault (RBAC, purge protection, firewall), private endpoint, audit logs, the generated application secret |

## Choices

- **Front Door Premium, not Standard.** Managed WAF rule sets and Private Link origins are Premium-only, and
  together they are what makes Front Door the single public entry. The cheaper alternative (Standard with
  public origins) cannot lock the origins down properly: Container Apps IP restrictions take CIDRs, not the
  `AzureFrontDoor.Backend` service tag, and ingress cannot check the `X-Azure-FDID` header, so the app would
  have to. Premium has a fixed monthly fee that dominates the bill of a small environment.
- **Private Link approvals are a manual step.** Each Private Link origin creates a pending private endpoint
  connection on the storage account and on the Container Apps environment. The azurerm provider has no
  resource to approve an incoming connection, so it is approved once per environment with the Azure CLI
  (see Deploy). Until then Front Door answers with errors for that origin.
- **Storage static website, not Static Web Apps.** Static Web Apps brings its own global edge, so it would sit
  behind Front Door as a second CDN with its own rules. A storage account behind Front Door gives one edge, one
  WAF and one cache, and Private Link keeps the account closed. Client-side routes are served by setting
  `index.html` as the 404 document, which returns the right page with a 404 status; add a Front Door rule set
  that rewrites extension-less paths to `/index.html` if that matters for you.
- **External ingress on a closed environment.** "External" in Container Apps means reachable from outside the
  environment; with the environment's public network access disabled, the only way in is the Front Door
  private endpoint. A workload profiles environment (Consumption profile) is required for private endpoints.
- **CI owns the image.** `api_image` (a public placeholder by default) is used when the container app is
  created; `ignore_changes` on the image keeps Terraform from rolling back what CI deployed with
  `az containerapp update --image`. Pulling from a private Azure Container Registry needs a `registry` block
  with the app identity and the AcrPull role on that registry; it is left out because the placeholder is public.
- **Entra ID only for PostgreSQL.** Password authentication is disabled, so there is no administrator password
  anywhere. The API identity is made an Entra administrator so the stack works without running SQL; that is
  broader than the API needs. For least privilege, set `postgres_admin_group` to a group for people and
  migrations, create a restricted role for the API (below), then remove the API administrator resource.
- **Azure Managed Redis, not Azure Cache for Redis.** azurerm 5.15 has `azurerm_managed_redis`; it is the
  service Microsoft recommends for new workloads while Azure Cache for Redis is on a retirement path. Access keys
  are disabled: the API authenticates with an Entra token (username = its object ID) over TLS on port 10000.
  Azure has no managed Valkey; Managed Redis is protocol-compatible for a cache. `EnterpriseCluster` gives a
  single endpoint that works with any client.
- **Secrets: generated, write-only, read by identity.** The application secret comes from an `ephemeral`
  `random_password` and is written with `value_wo`, so it is never in the plan or the state. Container Apps
  resolves it from Key Vault with the API identity. Bump `app_secret_version` to rotate it.
- **The deployer must reach two data planes.** Terraform writes the secret into Key Vault and CI uploads the SPA
  to storage, both data-plane operations. Both firewalls deny by default and admit only the private endpoint
  and `deployer_ip_ranges`; run from a VNet-connected runner and leave the list empty to close them entirely.
  `grant_deployer_data_access` gives the identity running Terraform the two data roles it needs on these two
  resources; set it to `false` when `architectures/iam-keyless-ci` grants them to the CI identities.
- **Egress through the platform.** The apps subnet keeps default outbound access so the environment can pull
  public images; add a NAT gateway or Azure Firewall with a route table if you need a fixed or inspected egress.
- **Left out to keep the stack readable:** custom domain and managed certificate on Front Door, Azure Container
  Registry, NSG/VNet flow logs, Defender for Cloud plans, customer-managed keys, alerts, a migrations job, and
  automatic approval of the Private Link connections (possible with the `azapi` provider).

## What drives the cost

The Front Door Premium base fee plus requests and egress, PostgreSQL compute (burstable in dev, general purpose
with a zone-redundant standby in prod) and storage, the Managed Redis SKU (doubled with high availability),
Container Apps vCPU-seconds and memory (dev scales to zero), Log Analytics ingestion, and a small hourly fee per
private endpoint. Front Door Premium is the largest fixed cost of a quiet environment.

## Deploy

Prerequisites: Terraform ≥ 1.11, the Azure CLI, a subscription with the `Microsoft.App`, `Microsoft.Cdn`,
`Microsoft.Cache` and `Microsoft.DBforPostgreSQL` providers registered, and an identity that can create
resources and role assignments in it (your own, or the CI identity from `architectures/iam-keyless-ci/azure`).

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # set subscription_id and deployer_ip_ranges
terraform init -backend-config=storage_account_name=<state-account> -backend-config=resource_group_name=<state-rg>
terraform plan -out tfplan
terraform apply tfplan
```

Approve the two Front Door private endpoint connections (once per environment):

```bash
for target in "$(terraform output -raw storage_account_id)" "$(terraform output -raw container_app_environment_id)"; do
  for id in $(az network private-endpoint-connection list --id "$target" \
      --query "[?properties.privateLinkServiceConnectionState.status=='Pending'].id" -o tsv); do
    az network private-endpoint-connection approve --id "$id" --description "Front Door"
  done
done
```

Publish the SPA and deploy an API image (what CI does):

```bash
az storage blob upload-batch --auth-mode login --account-name "$(terraform output -raw spa_storage_account)" \
  --destination '$web' --source ./dist --overwrite
az containerapp update -g "$(terraform output -raw resource_group_name)" -n "$(terraform output -raw container_app_name)" \
  --image <registry>/<api>:<tag>
curl -sI "$(terraform output -raw url)/"
```

Least-privilege database role for the API (run from a host inside the VNet as a member of `postgres_admin_group`,
with `PGPASSWORD=$(az account get-access-token --resource-type oss-rdbms --query accessToken -o tsv)`):

```sql
SELECT * FROM pgaadauth_create_principal_with_oid('acme-dev-api-app', '<api identity principal id>', 'service', false, false);
GRANT CONNECT ON DATABASE app TO "acme-dev-api-app";
GRANT USAGE, CREATE ON SCHEMA public TO "acme-dev-api-app";
```

Then set `PGUSER` to that role name and remove the API administrator from `stack/data.tf`.

`prod` differs only in sizes and protections: more CPU and replicas (at least two), a zone-redundant environment,
general-purpose PostgreSQL with a zone-redundant standby, 35-day PITR and geo-redundant backups, Redis with high
availability, ZRS storage, a higher WAF rate limit, 365-day log retention, and a delete lock on the resource group.

## Checks

```bash
../../../scripts/check.sh architectures/web-app/azure   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked azurerm provider: names and their length limits, that only
Front Door is public (Private Link origins, closed environment, private database and cache, deny-by-default
firewalls), Entra-only access with no keys or passwords, TLS 1.3 on PostgreSQL, the API identity and its
read-only secret role, the WAF rule sets and rate limit, prod protections and input validation.
