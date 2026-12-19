#!/usr/bin/env bash
# End-to-end check against a running stack: two releases are published, served, rolled back; cache and
# security headers, the /dir redirect and the 404 page are checked; the form accepts a solved challenge once
# (replay 409), rejects bad input, a missing challenge, another origin and oversized bodies, drops honeypot
# spam, and rate limits. Needs curl and python3. Reads DOMAIN, HTTPS_PORT and ALLOWED_ORIGINS from .env.
set -euo pipefail
cd "$(dirname "$0")"
set -a; . ./.env; set +a

host="${DOMAIN:-localhost}"
port="${HTTPS_PORT:-443}"
site="https://${host}:${port}"
origin="${ALLOWED_ORIGINS%%,*}"
# -k: Caddy's internal CA on localhost. --resolve: works without DNS.
curl_() { curl -sSk --resolve "${host}:${port}:127.0.0.1" "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
header() { curl_ -o /dev/null -D - "$site$1" | tr -d '\r' | awk -v h="$(echo "$2" | tr A-Z a-z)" 'tolower($0) ~ "^"h":" {sub(/^[^:]*: */, ""); print}'; }
code() { curl_ -o /dev/null -w '%{http_code}' "$@"; }
submissions() { docker compose exec -T forms sh -c 'ls /data/submissions | wc -l'; }

previous="$(readlink site/current 2>/dev/null | sed 's#^releases/##' || true)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
run="smoke-$(date -u +%Y%m%d%H%M%S)"

# --- releases -----------------------------------------------------------------------------------
for r in a b; do
  cp -R example-site "$work/$r"
  sed -i "s/data-release=\"example\"/data-release=\"$run-$r\"/" "$work/$r/index.html"
  ./release.sh publish "$work/$r" "$run-$r" >/dev/null
done
grep -q "data-release=\"$run-b\"" <<<"$(curl_ "$site/")" || fail "latest release not served"
echo "ok   / serves release $run-b"

[ "$(header / cache-control)" = "no-cache" ] || fail "pages must be revalidated"
[ "$(header /assets/site.5d41402a.css cache-control)" = "public, max-age=31536000, immutable" ] || fail "assets must be immutable"
grep -q "max-age=63072000" <<<"$(header / strict-transport-security)" || fail "HSTS missing"
grep -q "default-src 'self'" <<<"$(header / content-security-policy)" || fail "CSP missing"
[ -z "$(header / server)" ] || fail "Server header must be removed"
echo "ok   cache and security headers"

[ "$(code "$site/about")" = 308 ] || [ "$(code "$site/about")" = 301 ] || fail "/about must redirect to /about/"
[ "$(code "$site/about/")" = 200 ] || fail "/about/ must serve about/index.html"
[ "$(code "$site/missing-page/")" = 404 ] || fail "missing pages must be 404"
grep -q "Page not found" <<<"$(curl_ "$site/missing-page/")" || fail "the release's 404 page must be served"
echo "ok   /dir redirect, index.html and 404 page"

./release.sh rollback "$run-a" >/dev/null
grep -q "data-release=\"$run-a\"" <<<"$(curl_ "$site/")" || fail "rollback not served"
echo "ok   rollback to $run-a"

# --- form ---------------------------------------------------------------------------------------
solve() { # prints the base64 solution of a fresh challenge
  curl_ "$site/api/challenge" | python3 -c '
import base64, hashlib, json, sys
c = json.load(sys.stdin)
n = next(i for i in range(c["maxnumber"] + 1) if hashlib.sha256((c["salt"] + str(i)).encode()).hexdigest() == c["challenge"])
print(base64.b64encode(json.dumps({**c, "number": n}).encode()).decode())'
}
post() { curl_ -o "$work/out" -w '%{http_code}' -X POST "$site/api/contact" -H "origin: $origin" -H 'content-type: application/json' "$@"; }

before="$(submissions)"
sol="$(solve)"
body="{\"name\":\"Ana\",\"email\":\"ana@example.com\",\"message\":\"Hello\",\"altcha\":\"$sol\"}"
[ "$(post -d "$body")" = 202 ] || fail "valid submission: $(cat "$work/out")"
[ "$(submissions)" = "$((before + 1))" ] || fail "submission not stored"
[ "$(post -d "$body")" = 409 ] || fail "replayed challenge must be refused: $(cat "$work/out")"
echo "ok   valid submission stored once, replay refused"

[ "$(post -d "{\"name\":\"Ana\",\"email\":\"not-an-address\",\"message\":\"Hi\",\"altcha\":\"$(solve)\"}")" = 400 ] || fail "bad e-mail must be 400"
[ "$(post -d '{"name":"Ana","email":"ana@example.com","message":"Hi"}')" = 403 ] || fail "missing challenge must be 403"
[ "$(post -d '{"name":"Bot","email":"bot@example.com","message":"buy","website":"http://spam"}')" = 202 ] || fail "honeypot must look accepted"
[ "$(submissions)" = "$((before + 1))" ] || fail "honeypot submission must not be stored"
[ "$(curl_ -o /dev/null -w '%{http_code}' -X POST "$site/api/contact" -H 'origin: https://evil.example' -H 'content-type: application/json' -d "$body")" = 403 ] || fail "other origins must be 403"
[ "$(curl_ -o /dev/null -w '%{http_code}' -X POST "$site/api/contact" -H "origin: $origin" -H 'content-type: text/plain' -d 'x')" = 415 ] || fail "non-JSON must be 415"
python3 -c 'print("{\"message\":\"" + "x" * 20000 + "\"}")' > "$work/big.json"
[ "$(post --data-binary "@$work/big.json")" = 413 ] || fail "bodies over 16 KB must be 413"
echo "ok   validation, bot check, honeypot, origin and size limits"

[ -z "$(docker port "$(docker compose ps -q forms)")" ] || fail "the forms container must not publish a port"
if docker compose exec -T forms python -c 'import socket; socket.create_connection(("1.1.1.1", 443), timeout=3)' 2>/dev/null; then
  fail "the forms container must have no route to the internet"
fi
echo "ok   forms container reachable only through Caddy, with no route out"

limited=no
for _ in $(seq 30); do
  [ "$(code "$site/api/challenge")" = 429 ] && { limited=yes; break; }
done
[ "$limited" = yes ] || fail "the form must be rate limited per IP"
echo "ok   per-IP rate limit"

[ -z "$previous" ] || ./release.sh rollback "$previous" >/dev/null
echo "smoke test passed"
