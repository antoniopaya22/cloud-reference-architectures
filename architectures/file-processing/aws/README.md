# File upload and processing on AWS

API Gateway (HTTP API) → Lambda issues presigned POSTs → the browser uploads straight to S3 → GuardDuty Malware
Protection for S3 scans and tags the object → its verdict (EventBridge) goes through SQS to a Lambda processor →
Textract extracts the text → status and text land in DynamoDB. One customer-managed KMS key encrypts everything.

```
client ─1─ POST /uploads ──▶ HTTP API ──▶ Lambda "api" ──▶ DynamoDB "files" (pending)
   │                          JWT (prod)   │ s3:PutObject on incoming/* only
   │◀── presigned POST (key, size, type, 5 min) ─┘
   │
   └─2─ POST file ──▶ S3 "uploads" incoming/<tenant>/<file-id>   (KMS, versioned, private, CORS)
                        │ bucket policy: nobody but the scanner reads an object unless tagged NO_THREATS_FOUND
                        ▼
                  3 GuardDuty Malware Protection ── tags GuardDutyMalwareScanStatus
                        │
                  4 EventBridge "Object Scan Result" ──▶ SQS (+ DLQ) ──▶ Lambda "processor" ──▶ DynamoDB (done / rejected / review)
                                                          ▲                │ PNG/JPEG ≤ 10 MB: DetectDocumentText
                                                          │                └ PDF/TIFF/large: StartDocumentTextDetection
                                    SNS "textract-jobs" ──┘◀── Textract job completed
                  THREATS_FOUND, scanner errors, DLQ, queue age, 5xx ──▶ SNS "alerts" (e-mail)
```

## What gets created

| File | Resources |
|---|---|
| `stack/api.tf` | HTTP API with optional JWT authorizer, `POST /uploads` and `GET /uploads/{id}`, throttled `$default` stage with JSON access logs, the API function and its log group |
| `stack/storage.tf` | Uploads bucket: SSE-KMS with bucket key, versioning, public access block, no ACLs, CORS for browser POSTs, lifecycle rules, and the bucket policy that gates reads and tags on the scan verdict |
| `stack/scanning.tf` | GuardDuty Malware Protection plan for `incoming/` with tagging on, and the role it uses (AWS's documented policy, limited to this bucket and key) |
| `stack/events.tf` | EventBridge rule for scan results of this bucket, processor queue and dead-letter queue (KMS), Textract completion topic subscribed to the queue, queue policy |
| `stack/processor.tf` | Processor function fed by the queue with partial batch failures and a concurrency cap |
| `stack/data.tf` | DynamoDB `files` table: on-demand, PITR, stack key, TTL for records that never got an upload |
| `stack/iam.tf` | Roles for the API, the processor and Textract's notifications, each with only what it uses and the CI permissions boundary |
| `stack/alarms.tf` | Alerts topic (optional e-mail), EventBridge rules for malware found and scanner problems, alarms on dead letters, queue age, processor errors and API 5xx |
| `stack/kms.tf` | Stack key with yearly rotation, usable by CloudWatch Logs and by EventBridge, SNS and CloudWatch to deliver into encrypted queues and topics |
| `src/` | `api.py` (issues upload URLs, reports status) and `processor.py` (acts on verdicts and Textract completions) |

## Choices

- **The scan is a gate, enforced by S3 itself.** GuardDuty tags every scanned object with
  `GuardDutyMalwareScanStatus`. The bucket policy denies `GetObject` under `incoming/` to every principal except
  the scanner's role unless that tag is `NO_THREATS_FOUND`; an object not scanned yet has no tag, so it is denied
  too. Another statement lets only the scanner write or delete object tags, so nobody (not even an upload that tries
  to set tags) can mark a file clean. The processor is triggered by the verdict event, never by object creation.
- **Quarantine by tag, one bucket.** An infected object stays where it is, tagged `THREATS_FOUND`, unreadable by
  anyone, and is deleted after `quarantine_retention_days`; the record says `rejected` with the threat name and an
  alert goes out. `UNSUPPORTED`, `ACCESS_DENIED` and `FAILED` verdicts (password-protected archives, too large …)
  are never treated as clean: the record goes to `review` and the object expires like quarantine. Copying to
  separate clean and quarantine buckets would cost a copy per file and give the processor write access to
  uploads; the tag and the policy give the same guarantees. Security staff who must download samples need an
  explicit exception added to the `DenyReadsUnlessScannedClean` statement.
- **The tag can arrive after the event.** Tagging is a post-scan action, so the processor may get the verdict a
  moment before the tag exists. Its read is then denied, the message goes back to the queue and is retried
  (`ReportBatchItemFailures`). If tagging fails for good, GuardDuty emits a "Post Scan Action Failed" event,
  which the `scanner-health` rule sends to the alerts topic.
- **Presigned POST, not PUT.** A POST policy lets S3 enforce `content-length-range` (`max_upload_mb`), the exact
  `Content-Type` the client declared and the exact key; a presigned PUT checks none of the sizes. That is why the
  upload object in the API response has `fields` (form fields to send before the file) instead of `headers`.
  The URL carries the API role's permissions, which are `s3:PutObject` on `incoming/*` and nothing else.
- **Keys chosen by the server, per tenant.** `incoming/<tenant>/<file-id>`, where the tenant is the JWT claim named
  by `jwt_tenant_claim` (`sub` by default; use an organisation claim for per-tenant prefixes). Without
  `jwt_issuer` (dev) every caller shares the `public` tenant; production requires the issuer.
- **Textract: synchronous for images, asynchronous for documents.** PNG and JPEG up to 10 MB are one page, so
  `DetectDocumentText` answers in a second or two and needs nothing else. PDFs and TIFFs may have hundreds of pages
  and larger images exceed the synchronous limit: they go to `StartDocumentTextDetection`, Textract publishes the
  completion to an SNS topic, and the result is collected by the same processor. The function never waits on a
  job and is never billed for waiting. Plain text detection, not `AnalyzeDocument`: tables and forms cost more per
  page; switch only if you need them.
- **A queue in front of the processor in every environment.** The minimum tier sends EventBridge straight to
  Lambda; this stack puts SQS in between from day one, because it costs nothing at low volume and gives retries
  with backoff, a dead-letter queue to inspect and redrive, and a concurrency cap (`processor_max_concurrency`,
  sized to your Textract TPS quota) that delays work instead of dropping it.
- **Idempotent processing.** EventBridge, SNS and SQS deliver at least once. The processor claims a record with a
  conditional write that fails if the same ETag is already `done` or `rejected`; Textract jobs use a
  `ClientRequestToken` derived from the key and version, so a duplicate start returns the same job; the final
  writes overwrite with the same result. The real type is checked from the first bytes (`%PDF`, PNG, JPEG, TIFF
  signatures) before any OCR; a mismatch goes to `review`.
- **DynamoDB, not Aurora PostgreSQL.** The case diagram puts results in Aurora. Here the results are one record
  per file read by key, so DynamoDB on demand does it with no VPC, no connections to manage and nothing to pay when
  idle. The table keeps up to `max_text_chars` (30 000) characters with a `truncated` flag; for long documents
  write the full text to a `results/` prefix and keep the key in the record. Move to Aurora Serverless v2 when you
  need SQL across files.
- **Lambda behind an HTTP API, not ECS Fargate.** Issuing a URL is a few milliseconds of work; a Fargate service
  would need a VPC, a load balancer and a task running all the time.
- **Lifecycle.** Incomplete multipart uploads are aborted after a day; anything without a clean verdict expires
  after `quarantine_retention_days`; originals expire after `original_retention_days` (the extracted text stays in
  the table); old versions after a day. Records whose URL was never used are removed by DynamoDB TTL after
  `pending_expiry_hours`. There is no "confirm upload" step: GuardDuty sees every object that arrives.
- **One key.** Uploads, table, queues, topics and logs use the stack key. The scanner role and the processor can
  decrypt through S3, SQS and DynamoDB only (`kms:ViaService`).
- **No VPC.** Both functions only call AWS APIs. Add an S3 gateway endpoint and interface endpoints if your
  organisation requires functions in a VPC.
- **Not served back.** Clean originals are never served from the API. If you add downloads, use presigned GETs on
  the clean object with `response-content-disposition=attachment`.

## What drives the cost

GuardDuty Malware Protection for S3 per GB scanned (and objects evaluated), Textract per page (text detection is
the cheapest analysis), Lambda duration × memory, SQS, SNS and EventBridge requests (cents at this volume),
DynamoDB request units and storage, S3 storage of originals until they expire, log ingestion, and a fixed monthly
fee for the KMS key. With no uploads the stack costs little more than the key.

## Deploy

Prerequisites: Terraform ≥ 1.11, `jq`, an AWS account in a region where GuardDuty Malware Protection for S3 and
Textract are available, and either your own credentials or the CI role created by
`architectures/iam-keyless-ci/aws` (which needs `guardduty:CreateMalwareProtectionPlan` and `iam:PassRole` on the
scanner role). GuardDuty threat detection does not need to be enabled.

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # set aws_account_id (and alarm_email)
terraform init -backend-config=bucket=<state-bucket>
terraform plan -out tfplan
terraform apply tfplan
```

Upload a file and follow it:

```bash
API=$(terraform output -raw api_url)
FILE=scan.png
RESP=$(curl -s -X POST "$API/uploads" -H 'content-type: application/json' \
  -d "{\"filename\":\"$FILE\",\"content_type\":\"image/png\",\"size\":$(stat -c%s "$FILE")}")
args=(); while IFS= read -r kv; do args+=(--form-string "$kv"); done \
  < <(jq -r '.upload.fields | to_entries[] | "\(.key)=\(.value)"' <<<"$RESP")
curl -s "${args[@]}" -F "file=@$FILE" "$(jq -r .upload.url <<<"$RESP")"   # 204: stored

curl -s "$API/uploads/$(jq -r .file_id <<<"$RESP")"   # pending → processing → done, with the text
```

To check the gate, upload the EICAR test string declared as `application/pdf`: the record ends `rejected` with
`EICAR-Test-File (not a virus)` and an alert arrives on the topic.

`prod` differs only in sizes and protections: a required JWT issuer, larger uploads, more processor concurrency,
90-day originals and 30-day quarantine, 365-day logs, a tighter queue-age alarm, deletion protection on the table
and no `force_destroy` on the bucket.

## Checks

```bash
../../../scripts/check.sh architectures/file-processing/aws   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked AWS provider: the tag gate in the bucket policy and who may
write tags, the verdict-driven trigger, the API role limited to `s3:PutObject` under `incoming/`, a processor that
can read but never write uploads and pass its role only to Textract, partial batch failures and the dead-letter
queue, the stack key on bucket, table, queues and topics, lifecycle and TTL, the JWT authorizer and production
protections, the permissions boundary on every role and input validation are verified without an account.
