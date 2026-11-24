# File upload and processing on GCP

Cloud Run function "api" issues V4 signed URLs → the browser uploads straight to the `incoming` bucket → Eventarc
sends each new object to the ClamAV scanner on Cloud Run (Google's malware-scanning reference architecture), which
moves it to `clean` or `quarantine` → Eventarc on `clean` runs the processor → Document AI OCR → status and text in
Firestore. Customer-managed Cloud KMS keys encrypt the buckets, the database and the OCR processor.

```
client ─1─ POST /uploads ──▶ Cloud Run function "api" ──▶ Firestore "files" (pending, TTL)
   │                          Cloud Run IAM      │ objectCreator on incoming only, signs with signBlob (no key)
   │◀── V4 signed PUT (object, type, size range, 5 min) ─┘
   └─2─ PUT file ──▶ GCS "incoming" (CMEK, CORS, abort multipart 1 d, delete after 2 d)
                        │ 3 Eventarc: object finalized
                        ▼
                  Cloud Run "scanner" (ClamAV, internal ingress) ◀── Cloud Scheduler: refresh signature mirror
                        ├── infected / encrypted ──▶ GCS "quarantine" ─ Eventarc ─┐
                        └── clean ─────────────────▶ GCS "clean" ─4─ Eventarc ────┤
                                                                                  ▼
                                    5 Cloud Run function "processor" ──▶ Document AI OCR ──▶ Firestore (done / rejected / review)
   log-based metrics (infected, scanner and processor errors) + undelivered events ──▶ Cloud Monitoring alerts (e-mail)
```

## What gets created

| File | Resources |
|---|---|
| `stack/storage.tf` | `incoming`, `clean`, `quarantine` and ClamAV signature mirror buckets: CMEK, uniform access, public access prevention, CORS on `incoming`, lifecycle rules |
| `stack/scanner.tf` | Scanner Cloud Run service (your build of the upstream image, configured through `CONFIG_JSON`), Eventarc trigger on `incoming`, Cloud Scheduler job refreshing the signature mirror |
| `stack/functions.tf` | API and processor functions packaged from `src/`, their source bucket and image repository, invoker bindings, Eventarc trigger on `quarantine` |
| `stack/data.tf` | Firestore Native database (PITR, CMEK, delete protection per environment) with a TTL on `expires_at`, Document AI OCR processor (CMEK) |
| `stack/iam.tf` | Service accounts for the API, the scanner, the processor, each trigger and the builds, with bucket-scoped or condition-scoped roles |
| `stack/kms.tf` | Stack key in the region (buckets, Firestore) and OCR key in the Document AI key region, both rotating every 90 days; grants to the service agents |
| `stack/monitoring.tf` | Optional e-mail channel, log-based metrics and alert policies for infected files, scanner and processor errors, and undelivered Eventarc events |
| `stack/main.tf` | Required APIs (left enabled on destroy) |
| `src/api/` | `POST /uploads` (signed URL + pending record) and `GET /uploads/{id}` |
| `src/processor/` | Marks quarantined files `rejected`; for clean files checks the real type, runs OCR and stores the text |

## Choices

- **Three buckets, so the scan is a gate.** Google Cloud has no native malware scanning for Cloud Storage. Following
  its reference architecture, uploads land in `incoming`, the scanner moves each object to `clean` or `quarantine`,
  and only an object finalized in `clean` starts processing. The processor cannot read `incoming` or
  `quarantine` at all; a file in `quarantine` is marked `rejected` from the event alone.
- **The scanner is Google's, built by you.** `scanner_image` is your build of
  [docker-clamav-malware-scanner](https://github.com/GoogleCloudPlatform/docker-clamav-malware-scanner); there is
  no public image, so the variable has no default and must point at Artifact Registry. The stack passes its
  configuration as `CONFIG_JSON` (bucket names, signature mirror, encrypted files quarantined). It runs with
  internal ingress (only Eventarc and Cloud Scheduler reach it), 4 GiB (clamd keeps the signatures in memory),
  CPU always allocated (freshclam runs between requests) and a startup probe that waits for clamd to load.
- **Own signature mirror.** freshclam reads from a bucket refreshed every two hours by Cloud Scheduler, instead
  of every instance hitting the ClamAV CDN, which rate-limits and blocks busy clients.
- **Encrypted files are quarantined.** A password-protected PDF cannot be scanned; the scanner treats it as
  infected (`Heuristics.Encrypted`) rather than letting it through. "No verdict" is never "clean".
- **Signed URL with the limits inside the signature.** The PUT is signed for one object name the server chose
  (`<tenant>/<file-id>`), the declared `content-type` and `x-goog-content-length-range: 0,<max>`; the client must
  send exactly those headers (they are in the API response). The URL carries the API identity's permissions:
  `roles/storage.objectCreator` on `incoming` only, which cannot read, list, delete or overwrite. Signing uses IAM
  `signBlob` on the API's own service account (`serviceAccountTokenCreator` on itself only): no key file exists.
- **Authentication by Cloud Run IAM.** Only principals in `api_invokers` may call the API; the tenant prefix is
  the `sub` of the ID token Cloud Run already verified. That fits service-to-service callers and Google
  identities. For end users of your own identity provider, put Identity-Aware Proxy or a load balancer with an
  authenticating backend in front, or verify the JWT in the function. Dev sets `allow_unauthenticated` so the
  sample can be tried right away; every caller then shares the `public` tenant.
- **Idempotent processing.** Eventarc delivers at least once and the processor's trigger retries errors. The
  processor claims the record in a Firestore transaction keyed on the object generation and skips generations
  already `done` or `rejected`; final writes are idempotent. The real type is checked from the first bytes;
  a mismatch goes to `review`.
- **Online OCR, one file per instance.** The processor sends the file to Document AI's generic OCR processor (the
  cheapest that extracts text) in one online request: up to 20 MB, hence `max_upload_mb ≤ 20`, and a page limit
  per request (see the Document AI quotas page). A document over the limit gets `review` instead of endless
  retries. The balanced tier adds Document AI batch processing for long documents; this stack does not.
  `processor_max_instances` with concurrency 1 caps the calls to Document AI and the bill.
- **Firestore, not Cloud SQL.** The case diagram puts results in Cloud SQL. Here the results are one record per
  file read by id, so a Firestore database of its own does it with no instance, no connections and no idle cost.
  The record keeps up to 30 000 characters with a `truncated` flag; write longer text to a results bucket if you
  need it. Move to Cloud SQL when you need SQL across files.
- **No extra queue.** Eventarc already puts a Pub/Sub subscription behind each trigger, and the processor retries
  failed events with backoff. The balanced tier makes that explicit with Pub/Sub, a dead-letter topic and push to
  Cloud Run; the `undelivered events` alert covers the gap meanwhile.
- **Lifecycle.** `incoming` aborts incomplete multipart uploads after a day and deletes anything older than
  `incoming_retention_days` (never scanned: scanner down, upload ignored), with soft delete off so unscanned files
  do not linger. `clean` keeps originals `clean_retention_days`, `quarantine` keeps infected files
  `quarantine_retention_days`. Records whose upload never arrived expire through Firestore TTL.
- **CMEK where it protects data.** Buckets and Firestore use the regional stack key. Document AI requires its key
  in a fixed region of its multi-region (`europe-west4` for `eu`, `us-central1` for `us`), hence a second key.
  Function images and logs stay on Google-managed keys, as in `serverless-api/gcp`.
- **Separate identities.** API, scanner, processor, each Eventarc trigger and Cloud Build run as their own service
  accounts. The scanner can read and delete in `incoming`, create in `clean` and `quarantine` (plus bucket listing,
  which it does at start-up) and maintain the mirror; nothing in the stack can read `quarantine`.

## What drives the cost

The scanner is the fixed cost: one warm instance with 4 GiB and always-allocated CPU in prod (dev scales to zero
and the first scan after idle waits for clamd to start). Then Document AI per page, function requests and
vCPU-seconds, Eventarc and Pub/Sub messages, Firestore operations, bucket storage until the lifecycle rules delete
it, Cloud Build minutes when code changes, Cloud Scheduler (one job) and a few cents per key version. Mind the
ClamAV signature mirror egress if you share it across regions.

## Deploy

Prerequisites: Terraform ≥ 1.11, a GCP project with billing, `gcloud`, Python with `pipx`, and an identity that
can apply it (your own or the CI identity from `architectures/iam-keyless-ci/gcp`) with permission to enable
services, create service accounts, IAM bindings, KMS keys, buckets, repositories, Firestore databases, Document AI
processors, Cloud Run services, functions, Eventarc triggers, scheduler jobs and monitoring resources, plus
`iam.serviceAccountUser` on the service accounts the stack creates.

Firestore and Document AI encrypt with your keys through service agents that Terraform's GA provider cannot
create. Create them once per project:

```bash
gcloud beta services identity create --service=firestore.googleapis.com --project=<project-id>
gcloud beta services identity create --service=documentai.googleapis.com --project=<project-id>
```

The scanner image and the signature mirror must exist before the scanner starts, so the first apply is in two
steps:

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # set gcp_project_id; scanner_image as below
terraform init -backend-config=bucket=<state-bucket>

# 1. Repository and signature mirror
terraform apply -target=module.stack.google_artifact_registry_repository.images \
                -target=module.stack.google_storage_bucket.cvd_mirror

# 2. Build the scanner and fill the mirror
git clone https://github.com/GoogleCloudPlatform/docker-clamav-malware-scanner ~/src/malware-scanner
IMAGE="$(terraform output -raw image_repository)/malware-scanner:$(git -C ~/src/malware-scanner rev-parse --short HEAD)"
gcloud builds submit ~/src/malware-scanner/cloudrun-malware-scanner --tag "$IMAGE"
pipx install cvdupdate
~/src/malware-scanner/cloudrun-malware-scanner/updateCvdMirror.sh "$(terraform output -raw cvd_mirror_bucket)"
# set scanner_image = "$IMAGE" in terraform.tfvars (a digest, @sha256:…, in prod)

# 3. Everything else
terraform plan -out tfplan
terraform apply tfplan

# Scans of large files take longer than the default acknowledgement deadline of the scan subscription
gcloud pubsub subscriptions update "$(terraform output -raw scan_trigger_subscription)" --ack-deadline=600
```

Upload a file and follow it (dev, open API):

```bash
API=$(terraform output -raw api_url)
FILE=scan.png
RESP=$(curl -s -X POST "$API/uploads" -H 'content-type: application/json' \
  -d "{\"filename\":\"$FILE\",\"content_type\":\"image/png\",\"size\":$(stat -c%s "$FILE")}")
curl -s -X PUT --upload-file "$FILE" \
  -H "content-type: $(jq -r '.upload.headers["content-type"]' <<<"$RESP")" \
  -H "x-goog-content-length-range: $(jq -r '.upload.headers["x-goog-content-length-range"]' <<<"$RESP")" \
  "$(jq -r .upload.url <<<"$RESP")"
curl -s "$API/uploads/$(jq -r .file_id <<<"$RESP")"   # pending → processing → done, with the text
```

In prod, add `-H "Authorization: Bearer $(gcloud auth print-identity-token)"` from an identity listed in
`api_invokers`. Upload the EICAR test string declared as `application/pdf` to check the gate: the file lands in
`quarantine`, the record ends `rejected` and the `infected` alert fires.

`prod` differs only in sizes and protections: authenticated API, a warm scanner instance and more of everything,
90-day originals, a tighter undelivered-events alert, delete protection on the database and the scanner, and
buckets that are not destroyed with their objects.

## Checks

```bash
../../../scripts/check.sh architectures/file-processing/gcp   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked Google provider: names (including the 30-character service
account limit), the bucket each trigger listens on (incoming → scanner, clean → processor, quarantine →
rejected), internal-only scanner and processor, the API limited to creating objects in `incoming`, the processor
limited to reading `clean`, nobody reading `quarantine`, Firestore grants conditioned on this database,
authentication by default, CMEK and public access prevention on every bucket, the Document AI key region,
lifecycle and TTL, production protections and input validation are verified without a project.
