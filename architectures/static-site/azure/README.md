# Static site on Azure

> **Scope.** This stack builds the storage + Front Door design of the case's services table, which is the edge of
> the *High scale* option (Front Door Premium, managed WAF, Private Link to Storage) in one region. The *Free* and
> *Production* options use Static Web Apps instead and are not built here (see Choices).

Front Door Premium is the only public entry point: it serves the site from a storage account static website
reached through Private Link, picks the live release and sets cache and security headers with its rules engine,
and sends `/api/*` to a Function App (Flex Consumption) that admits only this Front Door profile. The function
reads its one secret from Key Vault with its managed identity and stores each accepted submission as a blob.

```
browser ──HTTPS──▶ Front Door Premium + WAF (Default Rule Set 2.1, Bot Manager 1.1, per-IP limit on /api/)
                    │ rule sets: security headers · /assets/* a year · /dir → /dir/ · rewrite to releases/<id>/
                    ├── /*        ──Private Link (web)──▶ Storage static website $web/releases/<live_release>/…
                    ├── /assets/* ──Private Link (web)──▶ Storage static website $web/assets/…
                    └── /api/*    ──HTTPS──▶ Function App "form" (access restriction: AzureFrontDoor.Backend
                                             + this profile's X-Azure-FDID; user-assigned identity)
                                               ├─▶ Key Vault (RBAC): HMAC key, read at runtime
                                               └─▶ own storage account: container "submissions" (expiring)
```

## What gets created

| File | Resources |
|---|---|
| `stack/main.tf` | Resource group, optional `CanNotDelete` lock, Log Analytics workspace, Application Insights (Entra ID ingestion only), derived names |
| `stack/site.tf` | Site storage account (Entra ID only, TLS 1.2, firewall deny by default, versioning and soft delete) with the static website (`index.html`, `_errors/404.html`) |
| `stack/frontdoor.tf` | Front Door Premium profile and endpoint, optional custom domain with a managed certificate (TLS 1.2), Private Link origin for the site, origin for the function, routes `/*` (cached, compressed) and `/api/*` (not cached), two rule sets (security headers; assets, directory redirect, live release), WAF policy and security policy, access and WAF logs |
| `stack/form.tf` | The form's identity, its storage account (no shared keys) with the package and `submissions` containers and a lifecycle rule, Flex Consumption plan and Function App (Python 3.13) with access restrictions, role assignments, diagnostic settings |
| `stack/secrets.tf` | Key Vault (RBAC, purge protection), the HMAC secret written with `value_wo`, optional data roles for the deployer |
| `src/` | `function_app.py` (routes, Key Vault, create-only blob write), `form.py` (bot check, validation; the same file on every platform), `host.json`, `requirements.txt` |

## Choices

- **Front Door Premium, not Static Web Apps.** The design asks for an origin only the CDN can read. A storage
  account firewall cannot admit Front Door by service tag, and Standard has no Private Link, so a private storage
  origin means Premium, whose fixed monthly fee dominates the bill of a small site. If that fee is not justified,
  Static Web Apps (Standard for an SLA) is the cheaper all-in-one alternative from the case README: it has no
  origin to expose, but neither its edge rules nor its cache are this fine-grained.
- **Releases selected by a Front Door rule.** Each build goes to `releases/<id>/` and is never modified; the
  `LiveRelease` rule rewrites every page request into the folder named by `live_release`. Deploying is uploading
  the folder and applying with the new id; rolling back is applying with the previous one. The switch is a single
  configuration change, so no visitor sees a mix of two builds, but Front Door takes a few minutes to propagate it,
  and pages already at the edge stay for up to `html_cache_duration` (Microsoft does not document whether the cache
  key is taken before or after the rewrite, so the stack does not rely on it). Purge the endpoint if you cannot wait.
- **Hashed assets outside the releases.** Files under `assets_path` live in one shared `assets/` folder, cached a
  year at the edge and in the browser (`immutable`), so a visitor holding an old page still finds its assets. CI
  uploads them first and never deletes them in the same deploy.
- **Pages revalidated.** Browsers get `Cache-Control: no-cache` and revalidate every visit; Front Door keeps a page
  for `html_cache_duration` (one minute in dev, five in prod).
- **Edge logic in the rules engine.** Security headers (HSTS with preload, CSP, `X-Frame-Options`,
  `X-Content-Type-Options`, `Referrer-Policy`), the cache overrides, the release rewrite and the `/dir` → `/dir/`
  redirect are rules, not code. The redirect uses the server variable `{url_path:1}` (the path without its leading
  slash) because the provider requires a destination that starts with `/`; that syntax passes `terraform validate`
  but has not been exercised against a real profile here. Edge Actions (JavaScript at the edge) are not needed.
- **Private Link approval is a manual step.** The site origin creates a pending private endpoint connection on the
  storage account. The azurerm provider has no resource to approve an incoming connection, so it is approved once
  per environment with the Azure CLI (see Deploy). Until then Front Door answers with errors.
- **The function origin is not on Private Link.** Front Door Premium can reach a Function App through Private
  Link (target `sites`), but the app would then refuse code publishing from outside a VNet, and the Flex Consumption
  deployment (`func azure functionapp publish`) goes through the app's public deployment endpoint. Instead the main
  site denies by default and admits only the `AzureFrontDoor.Backend` service tag carrying this profile's
  `X-Azure-FDID` (the tag alone covers every Front Door customer); the deployment endpoint admits only
  `deployer_ip_ranges`. Moving the function into a VNet with Private Link, and publishing from a runner inside it,
  is the stricter variant.
- **Bot protection without a third party.** `form.py` issues proof-of-work challenges in the
  [ALTCHA](https://altcha.org) format signed with an HMAC key, verifies them statelessly and drops submissions that
  fill the hidden `website` field. The blob name is derived from the challenge signature and written with
  `overwrite=False` (`If-None-Match: *`), so a replayed challenge gets 409. On top, the WAF blocks clients above
  `form_rate_limit_per_minute` on `/api/` and the Bot Manager rule set blocks known bad bots, and
  `function_max_instances` caps what a spam wave can cost. Front Door WAF's JavaScript challenge and CAPTCHA
  actions are the managed alternative.
- **Secrets only at runtime.** The HMAC key comes from an ephemeral `random_password` written with `value_wo`,
  never in the plan or the state; the function reads it from Key Vault with its identity, which holds
  `Key Vault Secrets User` on that one secret. App settings hold names only; storage accounts have shared keys
  disabled and Application Insights accepts only Entra ID tokens.
- **No VNet, on purpose.** The function reaches Key Vault and its storage account over their public endpoints with
  Entra ID; their firewalls cannot name Flex Consumption's outbound addresses. With VNet integration, add private
  endpoints for both and close their firewalls (the web-app case shows the pattern).
- **Submissions share the function's storage account.** The Functions host needs `Storage Blob Data Owner` on its
  account, so a separate container in the same account adds no isolation; a separate account would, at the cost of
  one more account to secure. Blobs are deleted after `submission_retention_days`.
- **Left out:** the Azure DNS zone and records (pass `dns_zone_id` so Front Door validates the domain there, and add
  the CNAME to `endpoint_host_name`), per-PR previews (Static Web Apps staging environments), a second origin
  region (the high-scale option), alerts, and the CI identity (`architectures/iam-keyless-ci`).

## What drives the cost

The Front Door Premium base fee (the largest line for a small site), plus requests and data transfer out, WAF
requests, a small fee for the Private Link connection, Log Analytics ingestion, and almost nothing for storage
and Flex Consumption executions.

## Deploy

Prerequisites: Terraform ≥ 1.11, the Azure CLI, Azure Functions Core Tools v4, a subscription with the
`Microsoft.Cdn`, `Microsoft.Web` and `Microsoft.Storage` providers registered, and an identity that can create
resources and role assignments in it (your own, or the CI identity from `architectures/iam-keyless-ci/azure`).

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # set subscription_id and deployer_ip_ranges (prod: custom_domain)
terraform init -backend-config=storage_account_name=<state-account> -backend-config=resource_group_name=<state-rg>
terraform plan -out tfplan
terraform apply tfplan
```

Approve the Front Door private endpoint connection on the site storage (once per environment):

```bash
for id in $(az network private-endpoint-connection list --id "$(terraform output -raw storage_account_id)" \
    --query "[?properties.privateLinkServiceConnectionState.status=='Pending'].id" -o tsv); do
  az network private-endpoint-connection approve --id "$id" --description "Front Door"
done
```

Publish the form code, then a release (what CI does on every merge; `dist/` is the generator's output):

```bash
(cd ../../src && func azure functionapp publish "$(terraform output -raw function_app_name)" --python)

ACCOUNT=$(terraform output -raw site_storage_account)
RELEASE=$(git rev-parse --short HEAD)
# 1. hashed assets first, never deleted by a deploy
az storage blob upload-batch --auth-mode login --account-name "$ACCOUNT" -d '$web' --destination-path assets -s dist/assets
# 2. everything else as a new, immutable release, plus the shared 404 page
mv dist/assets "$RUNNER_TEMP/assets"
az storage blob upload-batch --auth-mode login --account-name "$ACCOUNT" -d '$web' --destination-path "releases/$RELEASE" -s dist
az storage blob upload --auth-mode login --account-name "$ACCOUNT" -c '$web' -n _errors/404.html -f dist/404.html --overwrite
# 3. switch
terraform apply -var "live_release=$RELEASE"

curl -sI "$(terraform output -raw url)/"
```

Roll back with
`terraform apply -var live_release=<previous id>`. The form in the site uses the ALTCHA widget with
`challengeurl="/api/challenge"` and posts JSON to `/api/contact` (see the AWS README for a snippet; Azure needs no
body hash header).

`prod` differs only in sizes and protections: a custom domain is required, bigger and more function instances,
five minutes of edge TTL per page, zone-redundant storage, 90-day submission retention, 365-day log retention and a
delete lock on the resource group.

## Checks

```bash
../../../scripts/check.sh architectures/static-site/azure   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with mocked azurerm and random providers: names and their length limits, a
private origin (Premium, Private Link to the static website, deny-by-default firewall, no shared keys), a function
that only answers this Front Door, the release rewrite and the shared assets, one-year assets and revalidated pages,
TLS 1.2 and HSTS with a managed certificate, a write-only HMAC key and no secret in the app settings, the WAF rule
sets and the form's rate limit, submission expiry, prod versus dev protections and input validation are verified
without a subscription.
