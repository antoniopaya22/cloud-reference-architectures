# Static site on AWS

> **Scope.** This stack is the *Production* option of the case: CloudFront with WAF and CloudFront Functions, a
> private versioned S3 origin and the form in Lambda. Subscribing the distribution to a flat-rate plan and per-PR
> previews happen outside it (see Choices); the *High scale* option adds an S3 origin group in a second region, Bot
> Control and Origin Shield on top of the same pieces.

CloudFront is the only public entry point: it serves the site from a private S3 bucket through Origin Access
Control, picks the live release with a CloudFront Function and a KeyValueStore, and sends `/api/*` to a Lambda
function URL that only this distribution can sign for. WAF sits in front of both; the form function stores each
accepted submission in a second, KMS-encrypted bucket and reads its one secret from Secrets Manager at runtime.

```
browser ──HTTPS──▶ CloudFront + WAF (managed rules, per-IP rate limits: site and /api/)
                    ├── /*          ──CloudFront Function (viewer request: live release from KeyValueStore,
                    │                  index.html, /dir → /dir/) ──OAC──▶ S3 "site" releases/<id>/…
                    ├── /assets/*   ──OAC──▶ S3 "site" assets/…     (hashed, one year, immutable)
                    ├── /_errors/*  ──OAC──▶ S3 "site" _errors/…    (404 page)
                    └── /api/*      ──OAC (SigV4)──▶ Lambda function URL "form" (AWS_IAM, capped concurrency)
                                                        ├─▶ Secrets Manager: HMAC key (read at runtime)
                                                        └─▶ S3 "submissions" (KMS, create-only, expiring)
```

## What gets created

| File | Resources |
|---|---|
| `stack/site.tf` | Site bucket: public access blocked, owner-enforced, SSE-S3, versioned (30-day expiry of overwritten objects), policy that admits only this distribution (`GetObject`, `ListBucket` so missing keys are 404) and denies plain HTTP |
| `stack/edge.tf` | OACs for S3 and Lambda, KeyValueStore with the `release` key, CloudFront Function (`cloudfront-js-2.0`), cache policies for assets (one year) and pages (per-release TTL), response headers policies (HSTS, CSP, frame, referrer, `Cache-Control` per kind), the distribution with four behaviours, HTTP/2+3 and the 404 page |
| `stack/waf.tf` | Web ACL in us-east-1: IP reputation, Common Rule Set, Known Bad Inputs, a per-IP rate limit on `/api/` and another on the whole site; logging of blocked/counted requests |
| `stack/form.tf` | Lambda function (Python 3.13, arm64, reserved concurrency, X-Ray) packaged from `src/`, its function URL (`AWS_IAM`), the two CloudFront invoke permissions, the HMAC secret (written with `secret_string_wo`), the submissions bucket (KMS, versioned, expiring) |
| `stack/iam.tf` | Function role: `PutObject` under `submissions/`, `GetSecretValue` on its secret, the stack key only through S3 and Secrets Manager, its log group, X-Ray |
| `stack/kms.tf` | Stack key with yearly rotation for submissions, the secret and the function logs |
| `src/` | `handler.py` (routes, Secrets Manager, conditional S3 write) and `form.py` (bot check, validation; the same file on every platform) |

## Choices

- **Releases selected at the edge, not overwritten.** Each build goes to `releases/<id>/` and is never touched
  again; the live release is one key in a CloudFront KeyValueStore that the viewer-request function reads. Deploying
  is changing that key and rolling back is changing it back: both reach every edge in seconds, there is no window
  where a page points at files that are not there yet, and no invalidation is needed, because the function rewrites
  the URI before the cache lookup, so every release has its own cache keys. Terraform sets the key once
  (`initial_release`) and then ignores it: CI owns the value, as with container images in the other cases.
- **Hashed assets outside the releases.** Files under `assets_path` (`/assets/` by default; `/_astro/` for Astro)
  have content hashes in their names, so they live in one shared `assets/` prefix, cached a year at the edge and in
  the browser (`immutable`). A visitor holding an old page still finds its assets after a deploy. CI uploads them
  first and never deletes them in the same deploy; prune assets no release references from time to time.
- **Pages revalidated.** Browsers get `Cache-Control: no-cache` and revalidate every visit against CloudFront
  (cheap 304s). The edge keeps a page for `html_edge_ttl_seconds` per release, which never delays a deploy since
  a new release is a new cache key.
- **Edge logic in a CloudFront Function, not Lambda@Edge.** Release lookup, `index.html` for directories and the
  `/dir` → `/dir/` redirect are sub-millisecond JavaScript billed per request (and included in the flat-rate
  plans). Security headers (HSTS with preload, CSP, `X-Frame-Options`, `Referrer-Policy`) come from response headers
  policies, not code. Tune `content_security_policy` to your site; the default allows only same-origin resources and
  the form widget's worker.
- **The 404 page lives in `_errors/`.** CloudFront fetches custom error pages through the cache behaviours, and
  whether the viewer-request function runs for that internal fetch is not something to depend on, so the page has a
  fixed key outside the releases that no function rewrites. The OAC may `ListBucket`, so a missing key is a real
  404 rather than a 403 that would hide permission mistakes.
- **The form behind the same CloudFront.** `/api/*` goes to a Lambda function URL with `AWS_IAM` auth and an OAC of
  type `lambda`: same domain, no CORS, no API Gateway, and the URL refuses anything not signed by this
  distribution (`lambda:InvokeFunctionUrl` and `lambda:InvokeFunction` with `lambda:InvokedViaFunctionUrl`, both
  conditioned on the distribution ARN). One consequence of OAC on Lambda: for `POST` the browser must send the
  SHA-256 of the body in `x-amz-content-sha256` (Lambda does not accept unsigned payloads); the snippet below does it.
- **Bot protection without a third party.** `form.py` issues proof-of-work challenges in the [ALTCHA](https://altcha.org)
  format signed with an HMAC key, verifies them statelessly, and drops submissions that fill the hidden `website`
  field. The object name is derived from the challenge signature and written with `If-None-Match: *`, so a replayed
  challenge gets 409. On top, WAF limits each IP to `form_rate_limit` requests per five minutes on `/api/`, and the
  reserved concurrency caps what a spam wave can cost. AWS WAF CAPTCHA/Challenge actions and Bot Control are the
  managed alternative (extra cost; the Challenge action needs the WAF JavaScript SDK for `fetch` calls).
- **Secrets only at runtime.** The HMAC key comes from an ephemeral `random_password` written with
  `secret_string_wo`, so it is never in the plan or the state; the function reads it from Secrets Manager with its
  own role. The environment holds names only, and nothing secret is ever sent to the browser. Bump
  `hmac_secret_version` to rotate it (challenges issued in the last ten minutes stop verifying).
- **Submissions are personal data.** They are encrypted with the stack key, expire after
  `submission_retention_days`, and the function can create them but not read or list them. Add an S3 event
  notification (SNS e-mail, a ticketing integration) when someone must act on each one.
- **SSE-S3 on the site bucket.** The files are public content; a KMS key would add a key policy for CloudFront and a
  KMS request on every cache miss for nothing.
- **Not expressible in this stack.** CloudFront flat-rate pricing plans (the design's Free and Pro plans) are a
  subscription made in the console; the AWS provider (~> 6.74) has no resource for them. Apply this stack, then
  subscribe the distribution, and check the plan's limits against what the stack uses (WAF rules, functions).
- **Left out:** Route 53 records and the ACM certificate (pass `aliases` and a us-east-1 `cloudfront_certificate_arn`;
  point an alias record at `cloudfront_domain_name`), CloudFront standard logs (send them to your central log
  destination), per-PR previews (Amplify Hosting or a second stack per preview), an S3 origin group in a second
  region (the high-scale option), alarms, and the CI identity (`architectures/iam-keyless-ci`).

## What drives the cost

CloudFront requests and data transfer out (or the flat-rate plan's fixed fee), the WAF web ACL with its rules and
requests, the CloudFront Function invocations, a fixed monthly fee for the KMS key and the secret, and almost nothing
for S3 storage and the form function. With no traffic the stack costs little more than WAF, the key and the secret.

## Deploy

Prerequisites: Terraform ≥ 1.11, AWS CLI v2 (the KeyValueStore API needs its SigV4A support), an AWS account, and
either your own credentials or the CI role created by `architectures/iam-keyless-ci/aws`.

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # set aws_account_id (prod: aliases + certificate)
terraform init -backend-config=bucket=<state-bucket>
terraform plan -out tfplan
terraform apply tfplan
```

Publish a build (what CI does on every merge; `dist/` is the generator's output with `404.html` at its root):

```bash
BUCKET=$(terraform output -raw site_bucket)
KVS=$(terraform output -raw key_value_store_arn)
RELEASE=$(git rev-parse --short HEAD)

# 1. hashed assets first, never deleted by a deploy
aws s3 sync dist/assets "s3://$BUCKET/assets"
# 2. everything else as a new, immutable release, plus the shared 404 page
aws s3 sync dist "s3://$BUCKET/releases/$RELEASE" --exclude 'assets/*'
aws s3 cp dist/404.html "s3://$BUCKET/_errors/404.html"
# 3. switch: every edge serves the new release within seconds
ETAG=$(aws cloudfront-keyvaluestore describe-key-value-store --kvs-arn "$KVS" --query ETag --output text)
aws cloudfront-keyvaluestore put-key --kvs-arn "$KVS" --key release --value "$RELEASE" --if-match "$ETAG"

curl -sI "$(terraform output -raw url)/"
```

Roll back by running step 3 with a previous release id (`aws s3 ls "s3://$BUCKET/releases/"`). Delete old releases
when you no longer want to roll back to them.

The form in the site uses the [ALTCHA widget](https://altcha.org) bundled with your build (so the CSP can stay
`script-src 'self'`), with `challengeurl="/api/challenge"`, and posts JSON with the body hash OAC needs:

```html
<form id="contact">
  <input name="name" required maxlength="100"> <input name="email" type="email" required maxlength="254">
  <textarea name="message" required maxlength="5000"></textarea>
  <input name="website" tabindex="-1" autocomplete="off" hidden>
  <altcha-widget challengeurl="/api/challenge" name="altcha"></altcha-widget>
  <button>Send</button>
</form>
<script type="module">
  const form = document.getElementById('contact');
  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    const body = JSON.stringify(Object.fromEntries(new FormData(form)));
    const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(body));
    const hash = [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, '0')).join('');
    const res = await fetch('/api/contact', {
      method: 'POST', body,
      headers: { 'content-type': 'application/json', 'x-amz-content-sha256': hash },
    });
    form.replaceWith(res.ok ? 'Thank you!' : `Error: ${(await res.json()).error}`);
  });
</script>
```

`prod` differs only in sizes and protections: an hour of edge TTL per page, higher WAF limits, 20 concurrent form
executions, 90-day submission retention, 365-day log retention, and buckets that `terraform destroy` will not empty.

## Checks

```bash
../../../scripts/check.sh architectures/static-site/aws   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with mocked AWS, archive and random providers: names, a private origin (public
access blocked, OAC on both origins, a SigV4-only function URL invokable only by this distribution), the release
lookup before the cache, one-year assets and revalidated pages, TLS 1.2 and HSTS with a custom domain, an
environment with no secret in it and a write-only HMAC key, the WAF scope and the form's own rate limit, prod versus
dev protections and input validation are verified without an account.
