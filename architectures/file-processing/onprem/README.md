# File upload and processing on a single host

> **Scope.** This compose file is the *minimum viable* option of the case: one host, Garage as the S3-compatible
> store, `clamd`, a Tesseract worker and PostgreSQL as both the status table and the job queue. The *balanced*
> option keeps the same API and worker containers but moves them to k3s or RKE2: Rook-Ceph provides RGW with bucket
> notifications to RabbitMQ (quorum queues and a dead-letter exchange) instead of the confirm call and the
> `SKIP LOCKED` queue, KEDA scales the workers on queue depth (to zero off-hours), and CloudNativePG runs PostgreSQL
> with a synchronous replica and backups to object storage.

The client asks the API for an upload URL, sends the file straight to Garage through Caddy, and confirms. The
worker streams the object to `clamd`; only a clean verdict moves it to the `clean` bucket, and only objects in
`clean` are ever read by OCR. Infected files, files that could not be scanned and files whose content does not
match the declared type go to `quarantine`.

```
browser ──HTTPS──▶ proxy: Caddy ── <domain>/uploads* ──▶ api (FastAPI) ──▶ postgres: files (status, text, queue)
   │                  │                1 · POST /uploads → presigned PUT URL (5 min, key chosen by the API)
   │                  │                3 · POST /uploads/{id}/confirm → status "uploaded"
   └── 2 · PUT ──────▶└── s3.<domain> ──▶ garage :3900   buckets: incoming ─▶ clean | quarantine
                                             ▲
   network "backend" (internal: no internet) │ 4 · claim (SKIP LOCKED), HEAD, stream to clamd (INSTREAM)
                                         worker ──▶ clamav (clamd + freshclam, network "updates" for signatures)
                                             │ 5 · clean → copy to clean, delete from incoming → Tesseract → postgres
                                             └ 5'· infected/unscannable/wrong type → quarantine, status rejected/review
```

## What gets created

| File | Purpose |
|---|---|
| `docker-compose.yml` | Services `proxy`, `api`, `worker`, `garage`, `garage-init` (one-shot), `clamav`, `postgres`; networks `edge`, internal `backend` and `updates` (freshclam only); volumes for Caddy, Garage metadata and data, ClamAV signatures and PostgreSQL; eight file-based secrets |
| `caddy/Caddyfile` | `$DOMAIN` → API (16 KB body limit, identity header stripped), `s3.$DOMAIN` → Garage S3 (body limited to `MAX_UPLOAD_MB`), security headers |
| `garage/garage.toml` | Single node, SQLite metadata, replication factor 1, path-style S3 only, admin API on the internal network; secrets read from files |
| `garage/bootstrap.py` | Buckets `incoming`, `clean`, `quarantine`; imports the API and worker keys with their grants; lifecycle rules and CORS through a temporary owner key it deletes afterwards |
| `postgres/initdb/10-schema.sh` | On first start: database `files`, table `files`, roles `api` and `worker` with column-level grants, `PUBLIC` revoked |
| `api/` | FastAPI: `POST /uploads`, `POST /uploads/{id}/confirm`, `GET /uploads/{id}`, `/healthz`; Dockerfile (non-root) |
| `worker/` | Queue consumer: size check, clamd scan, magic-byte check, move to `clean` or `quarantine`, Tesseract OCR (PDFs rasterised with `pdftoppm`), expiry of unused upload records; Dockerfile with `tesseract-ocr` and `poppler-utils` (non-root) |
| `secrets/generate.sh` | Creates every secret file with random values (keeps existing ones), including S3 keys in Garage's format |
| `secrets/*.example` | Shape of each secret file; the real files are git-ignored by `secrets/.gitignore` |
| `smoke-test.sh` | End to end against a running stack: PNG and PDF → `done` with text, EICAR → `rejected`, bad type → 400 |
| `.env.example` | Non-secret settings: domain, ports, public S3 URL, CORS origins, limits, retention, OCR language |

## Choices

- **Garage, not Ceph.** Ceph RGW is what the case uses at scale, but a monitor, a manager, OSDs and RGW are a lot
  for one host. Garage is a single binary that implements presigned URLs, `CopyObject`, lifecycle (expiration and
  abort incomplete multipart only, filters inside `Filter`) and bucket CORS. MinIO is left out: its community
  edition is no longer published as binaries or developed.
- **The client confirms the upload.** Garage has no bucket notifications, so after the `PUT` the client calls
  `/confirm` and the record becomes `uploaded`. The worker, not the API, checks that the object exists and that its
  size matches the declared one: the API's key cannot read anything (see below). Confirming before the upload has
  finished just puts the record back to `pending`.
- **PostgreSQL is the queue.** The worker claims one job with `UPDATE … WHERE file_id = (SELECT … FOR UPDATE SKIP
  LOCKED LIMIT 1)`, so `WORKER_REPLICAS` workers can share it without a broker. A job left in `processing` by a
  crashed worker is picked up again after 15 minutes; after three attempts it ends `failed`. Every step is safe to
  repeat: the object is copied before it is deleted, a job whose object is already in `clean` resumes at OCR, and
  repeated confirms of a file past `pending` change nothing.
- **Scanning is the gate.** An object leaves `incoming` only through the worker: to `clean` on `stream: OK`, to
  `quarantine/malware/…` on a detection (`rejected`, with the signature name), and to `quarantine/review/…` when
  clamd gives no verdict (size limit, error), the size does not match, or the first bytes do not match the
  declared type (`review`). No verdict is never treated as clean. OCR downloads only from `clean`.
- **Least privilege.** The API's S3 key has write-only permission on `incoming`: it can sign `PUT` URLs and
  nothing else, not even read the objects it signed for. The worker's key reads and writes the three buckets.
  Bucket settings are applied with a temporary owner key that `garage-init` deletes. The `api` database role can
  insert records and change only `status`; the `worker` role can update only the result columns; neither can
  delete. The admin token and RPC secret are only mounted into Garage and `garage-init`.
- **Tenants and keys.** The API chooses the object key, `<tenant>/<file_id>`, and signs the `Content-Type`; the URL
  expires after `UPLOAD_URL_TTL_SECONDS` (300). Without authentication everything lands under `public/`. Put an
  authenticating proxy in front (the commented `forward_auth` block in the Caddyfile, e.g. oauth2-proxy) and set
  `IDENTITY_HEADER`: the tenant then comes from that header, which Caddy removes from client requests, and status
  requests for another tenant's file return 404.
- **Size limits.** A presigned `PUT` cannot cap size, so three layers do: the API refuses declared sizes above
  `MAX_UPLOAD_MB`, Caddy refuses larger bodies on `s3.$DOMAIN`, and the worker sends anything whose real size
  differs from the declared one to review. clamd's `StreamMaxLength` (30M) stays above `MAX_UPLOAD_MB`; raise both
  together.
- **Lifecycle.** Incomplete multipart uploads are aborted after a day on every bucket. Objects still in `incoming`
  after `INCOMING_RETENTION_DAYS` (never confirmed, or never processed) expire, `quarantine` empties after
  `QUARANTINE_RETENTION_DAYS`, and `clean` keeps originals unless `CLEAN_RETENTION_DAYS` is set. Upload records
  left `pending` past `PENDING_TTL_HOURS` are marked `expired` by the worker.
- **Signatures.** `clamav/clamav` runs `clamd` and `freshclam` in one container; signatures live in a volume and are
  checked 12 times a day. ClamAV is the only service with internet access (network `updates`). With more than a
  couple of hosts, run your own mirror (`cvdupdate` or a caching proxy) and set `FRESHCLAM_CONF_PrivateMirror`:
  many hosts pulling from the public CDN get rate-limited.
- **Tesseract, PaddleOCR as the upgrade.** Tesseract is small and does well on clean printed text; install more
  `tesseract-ocr-<lang>` packages and set `OCR_LANG=eng+spa`. For scans, tables or complex layouts PaddleOCR is
  usually more accurate, at the price of a much larger image and more CPU or a GPU. Text is stored up to 30 000
  characters with a `truncated` flag; PDFs are rendered at 200 dpi up to `OCR_MAX_PAGES` pages.
- **Encryption.** TLS ends at Caddy (Let's Encrypt with a public name, Caddy's own CA for `localhost`); the hops
  behind it stay on private bridge networks on this host. Garage does not encrypt objects at rest (it implements
  SSE-C, where the client supplies the key on every request, which does not fit browser uploads), and neither does
  PostgreSQL: encrypt the host disks (LUKS) or the volume directory. That is this platform's equivalent of the
  cloud stacks' customer-managed key.
- **Docker secrets as files.** Each service gets only the secrets it uses, at `/run/secrets/<name>`. Compose
  secrets outside Swarm are bind mounts that keep the host file mode, so the files are `0644` inside a `0700`
  directory, and Garage is told to accept that (`GARAGE_ALLOW_WORLD_READABLE_SECRETS`). The S3 keys are random
  values in Garage's own format, imported by `garage-init`, so no service needs to read a key Garage generated.
- **Hardening by default.** `no-new-privileges` everywhere, all capabilities dropped (Caddy keeps
  `NET_BIND_SERVICE`; the ClamAV entrypoint keeps the five it needs to fix volume ownership and drop to its user),
  read-only root filesystems for Garage, the API and the worker, non-root API and worker, resource limits, rotated
  local logs.
- **Pinned to minor versions.** `caddy:2.10`, `dxflrs/garage:v2.5.0`, `clamav/clamav:1.5`, `postgres:17`,
  `python:3.13-slim`. Pin digests if you need reproducible pulls.
- **Left out:** backups (`pg_dump` or pgBackRest and a copy of the Garage volumes or a second Garage node; the most
  important addition before real data), alerting (scrape Garage's `/metrics` with the metrics token, watch the
  number of `uploaded` rows older than a few minutes and of `failed` and `rejected` rows), real-time notifications
  (status is polled), multipart upload signing, and high availability (a single host is a single point of failure).

## What drives the cost

One machine. clamd holds the signatures in memory (about 1–1.5 GB; the container is capped at 2 GB with
concurrent reloads off), OCR is CPU-bound (one or two cores per worker), and storage is the Garage data volume plus
backups. 4 vCPU and 8 GB RAM handle a few thousand pages a day; add workers before adding anything else.

## Deploy

Prerequisites: a Linux host with Docker Engine and the Compose plugin (v2.24+), `openssl`, and for a public
certificate DNS names `<domain>` and `s3.<domain>` pointing at the host with ports 80/443 open.

```bash
cp .env.example .env              # set DOMAIN, S3_PUBLIC_URL=https://s3.<domain>, CORS_ALLOWED_ORIGINS
./secrets/generate.sh             # random values in ./secrets (git-ignored)
docker compose up -d --build --wait

API=https://localhost
R=$(curl -sk -X POST $API/uploads -H 'content-type: application/json' \
  -d '{"filename":"scan.png","content_type":"image/png","size":'"$(stat -c %s scan.png)"'}')
curl -sk -X PUT "$(echo "$R" | jq -r .upload.url)" -H 'content-type: image/png' --data-binary @scan.png
ID=$(echo "$R" | jq -r .file_id)
curl -sk -X POST $API/uploads/$ID/confirm
curl -sk $API/uploads/$ID         # pending → uploaded → processing → done | rejected | review | failed
```

The first start of `clamav` may take a few minutes if it has to download signatures; `--wait` waits for it.
Changing lifecycle or CORS settings in `.env` takes effect with `docker compose run --rm garage-init`.

## Checks

```bash
docker compose config -q          # syntax and interpolation
./smoke-test.sh                   # against a running stack (curl, ImageMagick)
```

The stack was started from a clean copy with `HTTPS_PORT=18443`: all services reached healthy, `garage-init`
created the buckets, keys, lifecycle and CORS (and ran again without changes), and `smoke-test.sh` passed — a PNG
and a single-page PDF ended `done` with the OCR text, the EICAR string ended `rejected` (`Eicar-Test-Signature`)
with the object in `quarantine/malware/`, `incoming` was left empty, a disallowed type got 400 and an unknown id
404. The API's S3 key was refused listing and reading `incoming` and writing to `clean`; the `api` database role
was refused `DELETE`; the browser preflight to `s3.localhost` returned the configured CORS headers; and the worker
had no route to the internet.
