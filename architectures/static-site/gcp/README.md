# Static site on Google Cloud

> **Scope.** This stack is the load-balancer variant of the *Production* option: Cloud CDN and Cloud Armor in front
> of Cloud Storage, with the form on Cloud Run functions. The Firebase Hosting variant is not built here; the *High
> scale* option adds backend buckets in a second region to the same load balancer.

A global external Application Load Balancer with Cloud CDN is the single public entry point: it serves the site
from a private Cloud Storage bucket through two backend buckets (hashed assets, and pages of the live release
selected by a URL rewrite), and sends `/api/*` through Cloud Armor to a Cloud Run function that only accepts
traffic from the load balancer. The function gets its one secret from Secret Manager at runtime and stores each
accepted submission in a second bucket it can only write to.

```
browser ──HTTPS──▶ global external ALB (static IP, managed cert, TLS ≥ 1.2, HTTP → HTTPS)
                    ├── /api/*     ──▶ Cloud Armor (OWASP rules, Log4j, per-IP rate ban, adaptive protection)
                    │                    └─▶ serverless NEG ──▶ Cloud Run function "form" (ingress: LB only,
                    │                         own service account) ──▶ GCS "submissions" (create-only, expiring)
                    │                                                  ◀── Secret Manager: HMAC_KEY at start
                    ├── /assets/*  ──▶ backend bucket "assets" + Cloud CDN (a year) ─┐
                    └── /*         ──▶ rewrite to /releases/<live_release>/ ─▶ backend bucket "pages" + Cloud CDN
                                                                                     └─▶ GCS "site" (private:
                                                                                         load balancer agent only)
```

## What gets created

| File | Resources |
|---|---|
| `stack/site.tf` | Site bucket (public access prevention enforced, uniform access, versioned, website config `index.html` / `_errors/404.html`), read access for the load balancer's service agent, backend buckets `assets` and `pages` with Cloud CDN (`FORCE_CACHE_ALL`) and security headers |
| `stack/lb.tf` | Global IP, URL map (`/api/` → form, `assets_path` → assets, rest → pages rewritten into the live release); with `domain`: managed certificate, TLS policy, HTTPS proxy and an HTTP→HTTPS redirect; without: HTTP only |
| `stack/armor.tf` | Cloud Armor policy for the form: eight OWASP preconfigured WAF rules, Log4j (`cve-canary`), per-IP rate-based ban, adaptive protection |
| `stack/form.tf` | Source bucket and archive, Artifact Registry repository, Cloud Run function (Python 3.13, LB-only ingress, secret env from Secret Manager), invoker binding, serverless NEG and backend service, the HMAC secret (written with `secret_data_wo`), the submissions bucket |
| `stack/iam.tf` | Form service account (`objectCreator` on submissions, `secretAccessor` on its secret) and build service account (logs, source, image push) |
| `src/` | `main.py` (routes, conditional Cloud Storage write), `form.py` (bot check, validation; the same file on every platform), `requirements.txt` |

## Choices

- **Load balancer with Cloud CDN, not Firebase Hosting.** The design's requirements (an origin only the CDN can
  read, WAF in front of the form, edge rules for releases and cache) are what the load balancer gives; the price is
  the forwarding rule's fixed hourly fee. For a small site without those needs, Firebase Hosting (Blaze with budget
  alerts) is cheaper and brings preview channels per pull request.
- **A private bucket.** The site bucket enforces public access prevention, so nothing can be fetched at
  `storage.googleapis.com`; only the load balancer's service agent
  (`service-<project-number>@https-lb.iam.gserviceaccount.com`) may read it, which is the identity Google's
  backend bucket documentation names for private buckets, together with the `FORCE_CACHE_ALL` cache mode (Cloud
  Storage marks non-public objects `private, max-age=0`, which the other modes would not cache). This setup has been
  validated offline only; if the binding fails because the service agent does not exist yet, apply again once the
  backend buckets exist.
- **Releases selected by the URL map.** Each build goes to `releases/<id>/` and is never modified; the catch-all
  route rewrites the path prefix `/` to `/releases/<live_release>/`. Deploying is uploading the folder and applying
  with the new id; rolling back is applying with the previous one. The switch is one URL map change, so no visitor
  sees a mix of two builds; it takes a few minutes to reach every Google front end, and pages already cached stay
  for up to `html_cache_seconds` (invalidate `/*` on the URL map if a change must show at once).
- **Hashed assets outside the releases.** Requests under `assets_path` go to a second backend bucket on the same
  storage without a rewrite: the shared `assets/` folder, cached a year at the edge and in the browser. A visitor
  holding an old page still finds its assets. CI uploads them first and never deletes them in the same deploy.
- **Pages revalidated.** `client_ttl = 0` makes Cloud CDN send `max-age=0`, so browsers revalidate every visit;
  the edge keeps a page for `html_cache_seconds` (one minute in dev, five in prod). Google documents `default_ttl = 0`
  as "always revalidate"; whether the API accepts `client_ttl = 0` has not been exercised here.
- **Edge logic in the URL map and backend buckets, not Service Extensions.** The release rewrite is a route rule,
  security headers (HSTS with preload, CSP, `X-Frame-Options`, `X-Content-Type-Options`, `Referrer-Policy`) are custom
  response headers on the backend buckets and the backend service, and `index.html` for directories and the 404
  page come from the bucket's website configuration. Service Extensions plugins are WebAssembly modules built
  outside Terraform; none is needed for this.
- **One redirect the URL map cannot express.** `/blog` → `/blog/` needs "path without a file extension", and
  `regexMatch` route rules are only available to internal self-managed load balancers. Have the generator emit
  trailing-slash links (`trailingSlash: 'always'` in Astro, the default in Hugo); a request for `/blog` then relies on
  Cloud Storage's own website handling, which sees the rewritten path. Add a Service Extensions plugin if you need
  that redirect at the edge.
- **Cloud Armor on the form only.** Backend security policies evaluate requests that reach a backend service; the
  pages are cached static content on backend buckets, which accept only edge security policies (IP and geo rules).
  Add one when you have a block list. WAF rules run at sensitivity 1 to avoid false positives.
- **Bot protection without a third party.** `form.py` issues proof-of-work challenges in the
  [ALTCHA](https://altcha.org) format signed with an HMAC key, verifies them statelessly and drops submissions that
  fill the hidden `website` field. The object name is derived from the challenge signature and written with
  `if_generation_match=0`, so a replayed challenge gets 409. Cloud Armor bans IPs above `rate_limit_per_minute` on
  `/api/`, and `function_max_instances` with one request per instance caps what a spam wave can cost. reCAPTCHA
  Enterprise with Cloud Armor bot management is the managed alternative.
- **Ingress limited to the load balancer, invoker open.** Browsers cannot present a Google identity, so `allUsers`
  holds `run.invoker`; ingress `ALLOW_INTERNAL_AND_GCLB` is what keeps the internet off the function's own URL.
  (A Cloud Run service with `invoker_iam_disabled` and its default URL disabled is the alternative when you deploy
  the form as a container instead of a function.)
- **Secrets only at runtime.** The HMAC key comes from an ephemeral `random_password` written with `secret_data_wo`,
  never in the plan or the state; the platform resolves `HMAC_KEY` from Secret Manager with the function's service
  account when an instance starts. Plain environment variables hold names and settings only. Bump
  `hmac_secret_version` to rotate it; new instances pick it up.
- **Classic managed certificate, not Certificate Manager.** One Google-managed certificate per domain on the target
  proxy is enough for one host name; move to Certificate Manager (certificate map, DNS authorization) for wildcards,
  many domains or issuing the certificate before DNS points at the load balancer.
- **APIs are enabled outside the stack.** Enabling services needs `serviceusage.serviceUsageAdmin` and disabling
  them on destroy breaks other stacks in the project; enable them once (see Deploy).
- **Left out:** the Cloud DNS zone and records (point the domain's A record at `load_balancer_ip`), CMEK for the
  buckets and the secret, per-PR previews (Firebase Hosting preview channels), backend buckets in a second region
  (the high-scale option), uptime checks and alerting, and the CI identity (`architectures/iam-keyless-ci`).

## What drives the cost

The forwarding rule(s) of the load balancer (a fixed hourly fee) and data processed, Cloud CDN cache egress and
lookups, the Cloud Armor policy (per policy, per rule and per million requests), and almost nothing for storage, the
function (scales to zero), Secret Manager and builds. With no traffic the bill is roughly the forwarding rules plus
Cloud Armor.

## Deploy

Prerequisites: Terraform ≥ 1.11, the gcloud CLI, a Google Cloud project, and either your own credentials or the CI
identity created by `architectures/iam-keyless-ci/gcp`. Enable the APIs once:

```bash
gcloud services enable compute.googleapis.com storage.googleapis.com cloudfunctions.googleapis.com \
  run.googleapis.com cloudbuild.googleapis.com artifactregistry.googleapis.com secretmanager.googleapis.com \
  iam.googleapis.com --project <project-id>
```

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # set gcp_project_id (prod: domain)
terraform init -backend-config=bucket=<state-bucket>
terraform plan -out tfplan
terraform apply tfplan
```

Publish a build (what CI does on every merge; `dist/` is the generator's output with `404.html` at its root):

```bash
BUCKET=$(terraform output -raw site_bucket)
RELEASE=$(git rev-parse --short HEAD)
# 1. hashed assets first, never deleted by a deploy
gcloud storage rsync --recursive dist/assets "gs://$BUCKET/assets"
# 2. everything else as a new, immutable release, plus the shared 404 page
gcloud storage rsync --recursive --exclude '^assets/' dist "gs://$BUCKET/releases/$RELEASE"
gcloud storage cp dist/404.html "gs://$BUCKET/_errors/404.html"
# 3. switch
terraform apply -var "live_release=$RELEASE"

curl -sI "$(terraform output -raw url)/"
```

Roll back with `terraform apply -var live_release=<previous id>`. The form in the site uses the ALTCHA widget with
`challengeurl="/api/challenge"` and posts JSON to `/api/contact` (see the AWS README for a snippet; Google Cloud
needs no body hash header). The function code is part of the Terraform plan: changing `src/` uploads a new archive
and rebuilds it.

`prod` differs only in sizes and protections: a domain is required (no plain HTTP), five minutes of edge TTL per
page, a higher form rate limit and instance cap, 90-day submission retention, and buckets that are not emptied on
destroy.

## Checks

```bash
../../../scripts/check.sh architectures/static-site/gcp   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with mocked Google, archive and random providers: names and their length
limits, a private origin (public access prevention, read only by the load balancer agent, LB-only ingress for the
form), the release rewrite and the separate assets route, one-year assets and revalidated pages, HTTP only without a
domain and HTTPS with TLS 1.2 and HSTS with one, secrets resolved at runtime with a write-only value, the form's
create-only role, the Cloud Armor rate limit, submission expiry, prod versus dev protections and input validation
are verified without a project.
