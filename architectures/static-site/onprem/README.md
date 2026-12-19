# Static site on a single host

> **Scope.** This compose file is the *Free* on-premises option of the case: one host with Caddy serving the
> directory CI produces, and the form in a small container on the same host. The *Production* option runs two
> copies of this host behind an external CDN with synthetic monitoring, using the same release layout and
> `release.sh` on each; the *High scale* option adds a commercial CDN in front of two sites with health-checked DNS.
> Coolify (builds and per-PR previews) and PowerDNS are not part of this compose file.

Caddy terminates TLS, serves the live release from disk with the right cache and security headers, and sends
`/api/*` to the form container. Every deploy is a new directory, and the switch is the rename of one symlink.

```
browser ──HTTPS (80→443, HTTP/3)──▶ proxy: Caddy (automatic certificates, security headers, 16 KB on /api/*)
                                     ├── /assets/*  ──▶ ./site/assets/                    (a year, immutable)
                                     ├── /*         ──▶ ./site/current → releases/<id>/   (no-cache, 404 page)
                                     └── /api/*     ──▶ forms :8080 (network "forms", internal: no internet)
                                                          ├─ HMAC key: Docker secret
                                                          └─ volume "submissions": one JSON file per form
```

## What gets created

| File | Purpose |
|---|---|
| `docker-compose.yml` | Services `proxy` (Caddy, read-only root) and `forms` (built from `forms/`, read-only root, non-root); networks `edge` and internal `forms`; volumes for Caddy's certificates and the submissions; one file-based secret |
| `caddy/Caddyfile` | Site for `$DOMAIN`: TLS, compression, security headers (HSTS, CSP, frame, referrer, no `Server`), `/api/*` with a 16 KB body limit, `/assets/*` immutable, pages `no-cache` from `current`, the release's `404.html` |
| `forms/` | `app.py` (standard library HTTP service: challenge, contact, per-IP rate limit, create-only files, hourly expiry), `form.py` (bot check and validation, the same file as the cloud functions), Dockerfile |
| `release.sh` | `publish <dir> [id]`, `rollback <id>`, `list`, `prune <keep>` on `./site` |
| `example-site/` | A small build with the form (vanilla JS that solves the challenge) to try the stack and run the smoke test |
| `secrets/generate.sh` | Creates the HMAC key file (keeps an existing one); `secrets/.gitignore` keeps real files out of Git |
| `smoke-test.sh` | End to end against a running stack (see Checks) |
| `.env.example` | Non-secret settings: domain, ports, allowed origins, challenge difficulty, rate limit, retention |

## Choices

- **Releases on disk, switched by a symlink.** `release.sh publish` copies the build's hashed assets into the shared
  `site/assets/` (adding names, never deleting), stages everything else in `releases/.<id>.tmp`, renames it to
  `releases/<id>` once complete, and then renames a new `current` symlink over the old one. A rename is atomic, so
  every request is served entirely from one release; rolling back is the same rename to an older directory.
  Releases are immutable: publishing an existing id fails. `prune` keeps the newest ones and never the live one.
- **Caddy is enough.** For files on disk a cache like Varnish adds nothing. Caddy serves `index.html` for directories,
  redirects `/blog` to `/blog/` (308), and answers missing paths with the live release's `404.html`. Hashed assets
  get `Cache-Control: public, max-age=31536000, immutable`; pages get `no-cache`, so browsers revalidate with the
  ETag on every visit and see a new release at once.
- **The same form code as the cloud stacks.** `forms/form.py` is the file the Lambda, Azure and Cloud Run functions
  use: proof-of-work challenges in the [ALTCHA](https://altcha.org) format signed with an HMAC key (the self-hosted
  captcha of the case's extension table), server-side validation, a honeypot field, and a storage name derived from
  the challenge signature. Files are created with `O_EXCL`, so a replayed challenge gets 409. `app.py` adds a per-IP
  sliding-window limit (stock Caddy has no rate limiting; add the `caddy-ratelimit` module or Coraza if you need it at
  the proxy) and deletes submissions older than `SUBMISSION_RETENTION_DAYS`.
- **Secrets as files.** The HMAC key is a Docker secret mounted only into `forms`; it is not an environment variable
  and never reaches the browser. Compose secrets outside Swarm are bind mounts that keep the host file mode, so the
  file is `0644` inside a git-ignored directory; keep the host disk encrypted.
- **The form has no way out.** `forms` sits only on the internal `forms` network: Caddy reaches it, it reaches nothing,
  and it publishes no port.
- **Hardening by default.** `no-new-privileges`, all capabilities dropped (Caddy keeps `NET_BIND_SERVICE`), read-only
  root filesystems for both services, non-root form service, resource limits, rotated local logs.
- **Pinned to minor versions.** `caddy:2.10-alpine`, `python:3.13-slim`. Pin digests if you need reproducible pulls.
- **Your own server is not a CDN.** With visitors far from the host, put an external CDN in front and keep this host as
  origin (the Production option); cache headers already tell it what to keep.
- **Left out:** PowerDNS (point an A record at the host with your DNS provider), Coolify, a second host and the
  external CDN, synthetic monitoring, notification of new submissions (watch the volume or add a mailer behind the
  form), and backups of `caddy-data` and the submissions volume (the site itself is rebuilt from Git).

## What drives the cost

One small machine (1 vCPU and 1 GB RAM serve a lot of static traffic) and its outbound bandwidth, which is usually the
real limit. Operations time is patching the host and the two images.

## Deploy

Prerequisites: a Linux host with Docker Engine and the Compose plugin (v2.24+), `openssl`, and for a public certificate
a DNS name pointing at the host with ports 80/443 open.

```bash
cp .env.example .env              # set DOMAIN, ACME_EMAIL and ALLOWED_ORIGINS=https://<domain>
./secrets/generate.sh             # random HMAC key in ./secrets (git-ignored)
docker compose up -d --build --wait

./release.sh publish ./example-site          # or your generator's output: ./release.sh publish dist "$(git rev-parse --short HEAD)"
curl -sk https://localhost/
./release.sh list
./release.sh rollback <previous id>
```

In CI, copy the build to the host (`rsync -a dist/ host:/tmp/build-<id>/`) and run `release.sh publish` there.

## Checks

```bash
docker compose config -q          # syntax and interpolation
./smoke-test.sh                   # against a running stack (curl, python3)
```

The stack was started from a clean copy with `HTTP_PORT=18080`, `HTTPS_PORT=18443` and
`ALLOWED_ORIGINS=https://localhost:18443` (Docker 29.7, Compose 5.4): both services reached healthy and
`smoke-test.sh` passed. It published two releases and saw the newer one served, checked `no-cache` on pages,
`immutable` on assets, HSTS and CSP and no `Server` header, the 308 from `/about` to `/about/`, the release's 404
page, and a rollback to the older release; then a solved challenge was stored once and its replay refused with 409,
a bad e-mail got 400, a missing challenge 403, honeypot spam a 202 with nothing stored, another origin 403, a
non-JSON body 415 and a 20 KB body 413 from Caddy; the forms container had no published port and no route to the
internet, and the per-IP limit answered 429. The example site's JavaScript flow (fetch challenge, solve with
WebCrypto, post) was also run with Node against the stack and got 202.
