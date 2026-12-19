# Webhooks and resilient integrations on a single host

> **Scope.** This compose file is the *minimum viable* option of the case: one host, Caddy with TLS, a receiver
> container, a worker container and PostgreSQL acting as both inbox and queue (`SELECT … FOR UPDATE SKIP LOCKED`).
> The *balanced* option keeps the same receiver and worker code but moves them to k3s or RKE2: the receiver in
> several replicas behind the ingress, RabbitMQ quorum queues (one per provider, with a delivery limit and a
> dead-letter exchange) fed from the inbox by a relay, KEDA scaling the workers on queue depth, CloudNativePG for
> the inbox and OpenBao (through External Secrets Operator) for the signing secrets.

The provider sends the event with a Standard Webhooks signature. The receiver checks the HMAC over the untouched
body bytes and the timestamp window, inserts the raw event into the `inbox` table and answers `202` in a few
milliseconds; a redelivery of the same event answers `200 duplicate` and inserts nothing. Workers claim rows with
`SKIP LOCKED`, forward each event to the third-party API with a timeout, retries with back-off and jitter and a
circuit breaker, and mark it `processed`. An event that keeps failing ends `dead`, an alert fires, and
`replay_dead()` puts it back in the queue once the cause is fixed.

```
provider ──HTTPS POST /webhooks/<provider>──▶ proxy: Caddy (TLS, only POST /webhooks/* routed, 1 MB cap)
  webhook-id, webhook-timestamp,                │
  webhook-signature: v1,<HMAC-SHA256>           ▼
                       receiver ── reads ./secrets/signing/<provider> (read-only, current + previous secret)
                         │ 1 · HMAC over "<id>.<timestamp>.<raw body>", constant-time; timestamp within ±300 s
                         │ 2 · INSERT … ON CONFLICT (provider, event_id) DO NOTHING → 202 accepted | 200 duplicate
                         ▼
   network "backend" (internal: no internet)
                       postgres "webhooks": table inbox = raw event + queue entry
                         received ──claim (SKIP LOCKED, lease)──▶ processing ──▶ processed
                            ▲  back-off 10 s, 20 s, 40 s … (jitter)        │ attempts exhausted / 4xx
                            └──────────── transient failure ◀──────────────┴──▶ dead ──▶ alert, replay_dead()
                         ▲
                       worker × WORKER_REPLICAS ──network "egress"──▶ third-party API (TARGET_URL)
                         timeout 5 s, 3 tries, exponential back-off + full jitter, Idempotency-Key,
                         circuit breaker (5 failed events → pause 60 s), metrics :9100
```

## What gets created

| File | Purpose |
|---|---|
| `docker-compose.yml` | Services `proxy`, `receiver`, `worker`, `postgres` and, with the `mock` profile, `mock-target`; networks `edge`, internal `backend` and `egress` (worker only); volumes for Caddy and PostgreSQL; three file-based secrets plus the read-only `signing` directory |
| `caddy/Caddyfile` | `$DOMAIN` → receiver for `POST /webhooks/*` only, everything else 404; 1 MB body cap; security headers |
| `app/receiver.py` | Stdlib HTTP server: provider check, body limit (413), Standard Webhooks signature with several accepted secrets, timestamp window, insert into the inbox, 202/200; `/healthz` for the container only |
| `app/worker.py` | Claim loop, outbound call (timeout, retries, back-off with jitter, `Retry-After`, `Idempotency-Key`), circuit breaker, queue-level retry delay, dead-lettering, hourly purge, Prometheus metrics on `:9100` |
| `app/mock_target.py` | Stand-in third-party API for `smoke-test.sh`: counts calls per idempotency key, fails on demand |
| `app/common.py`, `app/Dockerfile` | JSON logs, Docker secrets, a small connection pool; one non-root image for the three scripts |
| `postgres/initdb/10-schema.sh` | On first start: `webhooks` database owned by a `NOLOGIN` role, `inbox` table with `UNIQUE (provider, event_id)`, `purge_inbox()` and `replay_dead()`, login roles `receiver` and `worker` with column-level grants |
| `secrets/generate.sh` | Random database passwords and one `whsec_…` signing secret per provider in `WEBHOOK_PROVIDERS` (existing files are kept) |
| `secrets/*.example` | Shape of each secret file; the real files are git-ignored by `secrets/.gitignore` |
| `monitoring/alerts.yml` | Prometheus rules: dead-lettered events, old backlog, circuit open for 10 minutes, worker down |
| `smoke-test.sh` | End to end against a running stack with the mock third party (see Checks) |
| `.env.example` | Non-secret settings: domain, ports, providers, tolerance, retention, retry and breaker settings, `TARGET_URL` |

## Choices

- **PostgreSQL is the inbox and the queue.** The design's minimum option saves RabbitMQ: the insert that stores
  the raw event is the enqueue, in one statement, so the gap between inbox and queue that the cloud stacks close
  with the provider's own retry simply does not exist here. Workers claim one row at a time with `UPDATE … WHERE id
  = (SELECT … FOR UPDATE SKIP LOCKED LIMIT 1)`, which counts the attempt and leases the row for `LEASE_SECONDS`;
  a worker that dies mid-event leaves a lease that expires and another worker picks the row up. Polling once a
  second per worker is negligible at hundreds of events a day; move to RabbitMQ (balanced option) when volume or
  per-provider queues make it worth a broker.
- **Signature: Standard Webhooks.** `webhook-id`, `webhook-timestamp` and `webhook-signature: v1,<base64>` with
  HMAC-SHA256 over `<id>.<timestamp>.<raw body>`; a `whsec_` secret is base64-decoded, any other is used as bytes.
  The body is read once as bytes and never parsed, the comparison is `hmac.compare_digest`, and a timestamp outside
  `SIGNATURE_TOLERANCE_SECONDS` (300) is refused even with a good signature: that is what stops replays. Providers
  with their own scheme (`Stripe-Signature`, `X-Hub-Signature-256` …) need a small `verify()` variant per provider;
  the rest of the pipeline stays the same.
- **Rotation without rejecting events.** Each provider's file may hold several secrets separated by spaces: the
  first is current, the others are still accepted. Put the new secret first, keep the old one until the provider
  has switched, then remove it. The receiver re-reads the file when it changes (by modification time), so neither
  step needs a restart, and a secret removed from the file is refused from the next request.
- **Signing secrets as files, not OpenBao.** The design allows "mounted from a protected file or read from
  OpenBao". On one host, OpenBao would be one more service to unseal, back up and keep available, and the receiver
  would still need a credential to reach it. Files in a `0700` directory, mounted read-only into the receiver only
  (the worker and PostgreSQL never see them), give the same separation for this option. A directory rather than
  one Compose secret per provider means adding a provider is a file plus `WEBHOOK_PROVIDERS`, with no change to the
  compose file. Move to OpenBao with External Secrets Operator in the Kubernetes option, where it also audits every
  read.
- **Idempotency.** `UNIQUE (provider, event_id)` makes a redelivery insert nothing (`200 duplicate`), before or
  after processing. A `processed` row is never claimed again. The remaining window is a crash after the third party
  answered and before the row is marked: the event is sent again, with the same `Idempotency-Key:
  <provider>:<event_id>` header, so a third party that honours it (most payment and ERP APIs do) applies it once.
  If your effect is a write to your own database instead, do it in the same transaction as the `processed` update.
- **Retries at two levels, and a breaker.** Inside one attempt the worker retries connection errors, timeouts,
  408, 429 and 5xx up to `TARGET_MAX_ATTEMPTS` (3) with exponential back-off and full jitter (0.5 s base, 8 s cap,
  `Retry-After` honoured up to the cap). A failed attempt puts the row back with a delay that doubles from
  `RETRY_BASE_SECONDS` (10 s, with equal jitter, capped at `RETRY_MAX_SECONDS`); after `MAX_DELIVERY_ATTEMPTS` (5)
  it becomes `dead`. Any other 4xx is permanent and goes to `dead` at once. `BREAKER_FAILURE_THRESHOLD` (5)
  consecutive failed events open the circuit for `BREAKER_COOLDOWN_SECONDS` (60): the worker stops claiming, so
  waiting events do not spend their attempts while the third party is down, and the first event after the
  cool-down is the trial call. The breaker lives in each worker's memory; with several replicas each one learns
  the outage on its own, which costs a few extra calls, not correctness.
- **Rate limits.** `WORKER_REPLICAS` is the concurrency towards the third party (one call at a time per worker).
  That is the minimum option's per-provider limit; a token bucket per provider (Redis) is the extension when a
  third party publishes per-second quotas.
- **Dead letters and replay.** `dead` rows keep their body, attempts and `last_error`. `WebhooksDeadLettered`
  fires at the first one. After fixing the cause, `SELECT replay_dead()` (or with a provider, or a provider and
  event id) sets them back to `received` with zero attempts.
- **Retention without partitions.** The design suggests date partitions, but a unique index on a partitioned
  PostgreSQL table must include the partition key, so `(provider, event_id)` could no longer be unique across days
  and duplicates would slip through at midnight. The table stays unpartitioned: each row gets `expires_at` from
  `INBOX_RETENTION_DAYS` (7), and the worker calls `purge_inbox()` every hour, which deletes finished (`processed`
  or `dead`) rows past it in batches. It is `SECURITY DEFINER`, so the worker needs no `DELETE`. Waiting rows are
  never purged. At high volume, split the dedup keys into a small unpartitioned table and keep the bodies in a
  date-partitioned one, or archive to object storage.
- **Least privilege.** The `receiver` role may insert the event columns and read only `id`, `provider` and
  `event_id` (for `RETURNING`): it cannot read bodies, change a row or delete. The `worker` role reads the inbox and
  may update only `status`, `attempts`, `available_at`, `last_error` and `processed_at`: it cannot insert, delete
  or alter a stored event. The schema belongs to a `NOLOGIN` owner. Only the receiver mounts the signing secrets.
- **Networks.** Caddy routes only `POST /webhooks/*`; `/healthz` and everything else answer 404 from outside.
  PostgreSQL sits on an internal network with no route out. The worker is the only service on `egress`, the
  network with a route to the internet, because it calls the third-party API. If that API only accepts registered
  IPs, send `egress` through an egress proxy (Squid or Envoy) with a fixed address.
- **Logs carry identifiers, not bodies.** Every line is JSON with `provider`, `event_id`, status and error; the
  body is already in the inbox.
- **Encryption.** TLS ends at Caddy (Let's Encrypt with a public name, Caddy's own CA for `localhost`); the hops
  behind it stay on private bridge networks on this host. PostgreSQL does not encrypt at rest: encrypt the host
  disk (LUKS) or the volume directory. That is this platform's equivalent of the cloud stacks' customer-managed key.
- **Hardening by default.** `no-new-privileges` everywhere, all capabilities dropped (Caddy keeps
  `NET_BIND_SERVICE`), read-only root filesystems and a non-root user for the app containers, resource limits,
  rotated local logs.
- **Pinned to minor versions.** `caddy:2.10-alpine`, `postgres:17-alpine`, `python:3.13-slim`, `psycopg 3.3.9`.
  Pin digests if you need reproducible pulls.
- **Left out:** backups (scheduled `pg_dump`, plus WAL archiving with pgBackRest if you cannot lose accepted
  events: the most important addition before real traffic), Prometheus and Alertmanager themselves, a WAF or the
  provider's IP allowlist in Caddy (commented in the Caddyfile), polling providers' event APIs when no inbound
  traffic is allowed, and high availability (a single host is a single point of failure).

## What drives the cost

One machine. 1 vCPU and 1 GB RAM handle hundreds of events a day with room to spare: the receiver and the worker
use a few tens of MB each and PostgreSQL most of the rest. Disk grows with bodies × retention. Then operations
time: patching the host and images, restoring backups, rehearsing the replay.

## Deploy

Prerequisites: a Linux host with Docker Engine and the Compose plugin (v2.24+), `openssl`, and for a public
certificate a DNS name pointing at the host with ports 80/443 open.

```bash
cp .env.example .env              # DOMAIN, WEBHOOK_PROVIDERS, TARGET_URL
./secrets/generate.sh             # passwords and secrets/signing/<provider> (git-ignored)
docker compose up -d --build --wait
```

Give each provider the URL `https://<domain>/webhooks/<provider>` and the content of `secrets/signing/<provider>`,
or, when the provider issues the secret, replace the file's content with theirs (no restart needed). Sending one by
hand:

```bash
ID=evt_$(date +%s); TS=$(date +%s); BODY='{"type":"payment.succeeded"}'
SIG=$(python3 -c 'import base64,hashlib,hmac,sys; s=open("secrets/signing/example").read().split()[0]
print("v1,"+base64.b64encode(hmac.new(base64.b64decode(s[6:]), f"{sys.argv[1]}.{sys.argv[2]}.{sys.argv[3]}".encode(), hashlib.sha256).digest()).decode())' "$ID" "$TS" "$BODY")
curl -sk https://localhost/webhooks/example -H "webhook-id: $ID" -H "webhook-timestamp: $TS" \
  -H "webhook-signature: $SIG" -H 'content-type: application/json' -d "$BODY"
```

**Inspect and replay dead letters.** Fix the cause first, then:

```bash
docker compose exec postgres psql -U postgres -d webhooks \
  -c "SELECT provider, event_id, attempts, last_error, received_at FROM inbox WHERE status = 'dead' ORDER BY received_at"
docker compose exec postgres psql -U postgres -d webhooks -c "SELECT replay_dead()"   # or replay_dead('<provider>'[, '<event_id>'])
```

**Alerts.** Run Prometheus attached to the `backend` network (`docker network connect
<project>-webhooks-integrations_backend prometheus`), scrape `worker:9100` as job `webhooks-worker`, and load
`monitoring/alerts.yml`.

## Checks

```bash
docker compose config -q          # syntax and interpolation
docker run --rm -v "$PWD/monitoring:/m:ro" --entrypoint promtool prom/prometheus:v3.5.0 check rules /m/alerts.yml
./smoke-test.sh                   # against a running stack with COMPOSE_PROFILES=mock (see .env.example)
```

The stack was started from a clean copy with `HTTPS_PORT=18443`, the `mock` profile, `RETRY_BASE_SECONDS=2` and
`BREAKER_COOLDOWN_SECONDS=20`: every service reached healthy and `smoke-test.sh` passed in about a minute. A signed
event was accepted (202), its redeliveries before and after processing answered 200 duplicate, the inbox held one
row and the third party received the raw body exactly once. A wrong signature, a body changed after signing, a
correctly signed but hour-old timestamp and missing headers got 401, an unknown provider 404 and a 300 KB body 413,
with nothing stored. With a new secret placed first in the file, events signed with the previous and with the new
secret were both accepted, an unrelated secret was refused, and removing the old secret took effect on the next
request. An event the mock refused with 503 was called 15 times (3 tries in each of 5 attempts), ended `dead` with
5 attempts, opened the circuit, and after `replay_dead()` waited for the cool-down and was delivered once. The
`receiver` role was refused reading bodies and updating rows; the `worker` role was refused `DELETE`, `INSERT` and
changing a stored body. `purge_inbox()` removed expired finished rows when run as `worker` and was refused to
`receiver`; outside the proxy, `/healthz` and `GET` requests answered 404; the alert rules passed `promtool`.
