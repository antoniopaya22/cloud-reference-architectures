# Web application on a single host

> **Scope.** This compose file is the *minimum viable* option of the case: one host, one PostgreSQL, Docker
> secrets. The larger on-premises options described in the case README (PostgreSQL with Patroni for high
> availability, OpenBao for secrets, Kubernetes) build on the same containers.


The same case with Docker Compose: Caddy terminates TLS and routes `/` to nginx (the SPA), `/api/*` to the API
container and, with the optional `auth` profile, `/auth/*` to Keycloak. PostgreSQL and Valkey sit on an internal
network with no route out; every password is a Docker secret file that never enters the repository.

```
browser ──HTTPS (80→443, HTTP/3)──▶ proxy: Caddy (automatic certificates, security headers)
                                     ├── /*       ──▶ spa: nginx-unprivileged (read-only, SPA fallback)
                                     ├── /api/*   ──▶ api: ${API_IMAGE}
                                     └── /auth/*  ──▶ keycloak (profile "auth")
   network "edge" ────────────────────────────────────────────┼─────────────────────────────
   network "backend" (internal: no internet)                  ▼
                                    postgres:17 (named volume, healthcheck)   valkey:8 (ACL users, no persistence)
```

## What gets created

| File | Purpose |
|---|---|
| `docker-compose.yml` | Services `proxy`, `spa`, `api`, `postgres`, `valkey`, `keycloak` (profile `auth`); networks `edge` and internal `backend`; volumes `postgres-data`, `caddy-data`, `caddy-config`; seven file-based secrets |
| `caddy/Caddyfile` | Site for `$DOMAIN`: TLS, compression, HSTS and other headers, path routing |
| `spa/nginx.conf` | Static server on 8080: `/healthz`, long cache for hashed assets, `no-cache` for `index.html`, fallback to `index.html` for client-side routes |
| `spa/site/` | Placeholder page; replace with your SPA build output |
| `postgres/initdb/10-roles.sh` | On first start: roles and databases `app` and `keycloak`, passwords read from secrets, `PUBLIC` revoked |
| `secrets/generate.sh` | Creates every secret file with random values (keeps existing ones) and builds the Valkey ACL file |
| `secrets/*.example` | Shape of each secret file; the real files are git-ignored by `secrets/.gitignore` |
| `.env.example` | Non-secret settings: `PROJECT`, `DOMAIN`, `ACME_EMAIL`, `API_IMAGE`, `API_PORT` |

## Choices

- **Caddy, not Traefik.** Automatic HTTPS with a few lines of configuration and no access to the Docker socket.
  With `DOMAIN=localhost` it issues certificates from its own CA (trust it or accept the browser warning); with a
  public DNS name pointing at the host it gets and renews Let's Encrypt/ZeroSSL certificates (ports 80 and 443 must
  be reachable). `caddy-data` holds the certificates and the ACME account: back it up or you will hit rate limits.
- **Two networks.** Only `proxy` publishes ports. `backend` is `internal: true`: PostgreSQL, Valkey and Keycloak's
  database traffic have no route to the internet and no published port. The API sits on both networks; if it needs
  to call external services it already has outbound access through `edge`.
- **Docker secrets as files, not environment variables.** Each service gets only the secrets it uses, mounted at
  `/run/secrets/<name>`; the official images read `*_FILE` variables (`POSTGRES_PASSWORD_FILE`) and the API is
  expected to do the same (`DB_PASSWORD_FILE`, `CACHE_PASSWORD_FILE`, `SESSION_SECRET_FILE`). Keycloak has no
  `*_FILE` support, so a two-line wrapper loads its two secrets into the process environment at start. Outside
  Swarm, Compose secrets are read-only bind mounts: the host files' permissions are what protects them (the
  directory content is git-ignored; keep the host disk encrypted and the files out of backups you do not trust).
- **One role per consumer.** The `postgres` superuser is for administration only; the API uses `app`, Keycloak
  uses `keycloak`, each owning only its database. The init script runs only on an empty volume: rotating a
  password later is `ALTER ROLE … PASSWORD` plus updating the secret file and restarting the consumer.
- **Valkey as a cache.** No RDB/AOF persistence, `maxmemory` with LRU eviction. The default user is disabled; the
  API authenticates as `app` (no `@dangerous` commands) and the healthcheck as a user that can only `PING`. Users
  live in an ACL file that is itself a secret, generated from `valkey_app_password`.
- **No TLS inside the host.** TLS ends at Caddy; the hops to nginx, the API, PostgreSQL and Valkey stay on private
  bridge networks on the same machine. Add TLS to PostgreSQL/Valkey if the data stores move to another host.
- **Hardening by default.** `no-new-privileges`, all capabilities dropped where the image allows it (`proxy` keeps
  only `NET_BIND_SERVICE`), read-only root filesystems for nginx and Valkey, non-root users for nginx, Valkey and
  Keycloak, CPU/memory limits, rotated local logs.
- **Pinned to minor versions.** `caddy:2.10`, `nginx-unprivileged:1.28`, `postgres:17`, `valkey:8`,
  `keycloak:26.4`. Pin digests (`image@sha256:…`) if you need reproducible pulls, and let Renovate/Dependabot bump
  them.
- **Placeholder API.** `traefik/whoami` echoes the request, which is enough to check routing. Set `API_IMAGE` and
  `API_PORT` to your image.
- **Left out:** backups (schedule `pg_dump` or pgBackRest to off-host storage; this is the most important
  addition before real data), monitoring and log shipping, database migrations (run them as a one-off
  `docker compose run --rm api <migrate>`), Keycloak realm configuration (import a realm JSON when you have one),
  high availability (a single host is a single point of failure: use the cloud stacks or Kubernetes for that),
  firewall rules on the host (allow only 80/443 and SSH).

## What drives the cost

One machine. 2 vCPU and 4 GB RAM run the stack comfortably at low traffic (Keycloak alone wants about 1 GB);
storage is the PostgreSQL volume plus backups. The rest is operations time: patching the host, renewing nothing
(Caddy does it), and restoring backups.

## Deploy

Prerequisites: a Linux host with Docker Engine and the Compose plugin (v2.24+), `openssl`, and for a public
certificate a DNS name pointing at the host with ports 80/443 open.

```bash
cp .env.example .env              # set DOMAIN, ACME_EMAIL, API_IMAGE, API_PORT
./secrets/generate.sh             # random values in ./secrets (git-ignored)
cp -r /path/to/your/build/* spa/site/
docker compose up -d --wait
docker compose --profile auth up -d   # optional: Keycloak at https://$DOMAIN/auth (user admin, password in secrets/keycloak_admin_password)

curl -sk "https://localhost/api/"
```

Update the API with `API_IMAGE=<new tag> docker compose up -d api`; the other services are not restarted.

## Checks

```bash
docker compose config -q                    # syntax and interpolation
docker compose --profile auth config -q
```

The stack was started with both profiles on a test host: Caddy served the SPA (including the client-side route
fallback) and `/api/*`, PostgreSQL accepted the `app` role over TCP, Valkey refused the disabled default user and
accepted `app`, and Keycloak answered its OpenID discovery document under `/auth`.
