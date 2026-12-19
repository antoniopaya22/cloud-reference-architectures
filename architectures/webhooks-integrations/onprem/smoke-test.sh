#!/usr/bin/env bash
# End-to-end check against a running stack started with the mock third party:
#   COMPOSE_PROFILES=mock, TARGET_URL=http://mock-target:8081/events (and short RETRY_BASE_SECONDS) in .env
# A signed event is accepted, stored and forwarded exactly once; redeliveries are duplicates; bad signatures,
# stale timestamps, unknown providers and oversized bodies are refused; the previous secret still works during
# a rotation; an event the third party keeps refusing ends `dead` and replay_dead() delivers it once fixed;
# the database roles cannot step outside their grants. Needs curl, python3 and openssl.
set -euo pipefail
cd "$(dirname "$0")"
set -a; . ./.env; set +a

port="${HTTPS_PORT:-443}"
host="${DOMAIN:-localhost}"
api="https://${host}:${port}"
provider="$(printf '%s' "${WEBHOOK_PROVIDERS:-example}" | cut -d, -f1)"
secret_file="secrets/signing/${provider}"
max_attempts="${MAX_DELIVERY_ATTEMPTS:-5}"

[ "${TARGET_URL:-}" = "http://mock-target:8081/events" ] \
  || { echo "set COMPOSE_PROFILES=mock and TARGET_URL=http://mock-target:8081/events in .env" >&2; exit 1; }
grep -qx mock-target <<<"$(docker compose ps --status running --services)" \
  || { echo "mock-target is not running (COMPOSE_PROFILES=mock docker compose up -d --wait)" >&2; exit 1; }

# -k: Caddy's internal CA on localhost. --resolve: works without DNS.
curl_() { curl -sSk --resolve "${host}:${port}:127.0.0.1" "$@"; }
sql() { docker compose exec -T postgres psql -U postgres -d webhooks -tAc "$1"; }
target() { # target <path> [json body] → JSON from the mock third party
  docker compose exec -T mock-target python -c 'import sys,urllib.request as u
d=sys.argv[2].encode() if len(sys.argv)>2 else None
print(u.urlopen(u.Request("http://127.0.0.1:8081"+sys.argv[1], data=d, method="POST" if d else "GET")).read().decode())' "$@"
}
stat_() { target /_stats | python3 -c "import json,sys; print(json.load(sys.stdin)$1)"; }
as_role() { # as_role <role> <sql> → psql output, exit status of psql
  docker compose exec -T postgres sh -c "PGPASSWORD=\$(cat /run/secrets/db_$1_password) psql -h 127.0.0.1 -U $1 -d webhooks -tAc \"$2\"" 2>&1
}
sign() { # sign <id> <timestamp> <secret> <body> → one "v1,<base64>" entry
  python3 -c 'import base64,hashlib,hmac,sys
i,t,s,b=sys.argv[1:5]
k=base64.b64decode(s[6:]) if s.startswith("whsec_") else s.encode()
print("v1,"+base64.b64encode(hmac.new(k,f"{i}.{t}.".encode()+b.encode(),hashlib.sha256).digest()).decode())' "$@"
}
post() { # post <provider> <id> <timestamp> <signature header> <body> → HTTP status
  curl_ -o /dev/null -w '%{http_code}' -X POST "$api/webhooks/$1" -H 'content-type: application/json' \
    -H "webhook-id: $2" -H "webhook-timestamp: $3" -H "webhook-signature: $4" --data-binary "$5"
}
send() { # send <id> <body> [secret] → HTTP status of a correctly signed delivery
  local ts; ts="$(date +%s)"
  post "$provider" "$1" "$ts" "$(sign "$1" "$ts" "${3:-$current}" "$2")" "$2"
}
check() { # check <got> <want> <what>
  [ "$1" = "$2" ] || { echo "FAIL  $3: expected $2, got $1" >&2; exit 1; }
  echo "ok    $3 ($1)"
}
wait_status() { # wait_status <event id> <status> <seconds>
  local s=""
  for _ in $(seq "$3"); do
    s="$(sql "SELECT status FROM inbox WHERE provider = '$provider' AND event_id = '$1'")"
    [ "$s" = "$2" ] && break
    sleep 1
  done
  check "$s" "$2" "event $1 reaches $2"
}

current="$(awk '{print $1}' "$secret_file")"
original="$(cat "$secret_file")"
trap 'printf "%s\n" "$original" > "$secret_file"; target /_control "{\"fail\": []}" >/dev/null 2>&1 || true' EXIT
target /_control '{"fail": []}' >/dev/null
run="$(date +%s)-$RANDOM"

# 1. accepted, stored, forwarded once; redeliveries are duplicates
id="evt_ok_$run"; body="{\"id\":\"$id\",\"type\":\"payment.succeeded\",\"amount\":1999}"
check "$(send "$id" "$body")" 202 "signed event accepted"
check "$(send "$id" "$body")" 200 "same event again is a duplicate"
wait_status "$id" processed 30
check "$(send "$id" "$body")" 200 "redelivery after processing is a duplicate"
sleep 3
check "$(stat_ "['deliveries']['$provider:$id']")" 1 "third party received it exactly once"
check "$(stat_ "['body_sha256']['$provider:$id']")" "$(printf '%s' "$body" | sha256sum | cut -d' ' -f1)" "forwarded body is the raw body"
check "$(sql "SELECT count(*) FROM inbox WHERE provider = '$provider' AND event_id = '$id'")" 1 "one inbox row"

# 2. refused before anything is stored
id="evt_bad_$run"; body='{"type":"payment.succeeded"}'; ts="$(date +%s)"
check "$(post "$provider" "$id" "$ts" "v1,$(printf 'forged' | base64)" "$body")" 401 "wrong signature"
check "$(post "$provider" "$id" "$ts" "$(sign "$id" "$ts" "$current" "$body ")" "$body")" 401 "body changed after signing"
old=$((ts - 3600))
check "$(post "$provider" "$id" "$old" "$(sign "$id" "$old" "$current" "$body")" "$body")" 401 "stale timestamp, valid signature"
check "$(curl_ -o /dev/null -w '%{http_code}' -X POST "$api/webhooks/$provider" --data-binary "$body")" 401 "missing headers"
check "$(post nosuchprovider "$id" "$ts" "$(sign "$id" "$ts" "$current" "$body")" "$body")" 404 "unknown provider"
check "$(python3 -c 'print("x" * 300000, end="")' | curl_ -o /dev/null -w '%{http_code}' -X POST "$api/webhooks/$provider" \
  -H "webhook-id: $id" -H "webhook-timestamp: $ts" -H 'webhook-signature: v1,x' --data-binary @-)" 413 "oversized body"
check "$(sql "SELECT count(*) FROM inbox WHERE event_id = '$id'")" 0 "nothing stored for refused requests"

# 3. rotation: the new secret first, the previous one still accepted
new="whsec_$(openssl rand -base64 32)"
printf '%s %s\n' "$new" "$original" > "$secret_file"
check "$(send "evt_rot_old_$run" '{"n":1}' "$current")" 202 "previous secret accepted during rotation"
check "$(send "evt_rot_new_$run" '{"n":2}' "$new")" 202 "new secret accepted"
check "$(send "evt_rot_bad_$run" '{"n":3}' "whsec_$(openssl rand -base64 32)")" 401 "unrelated secret refused"
printf '%s\n' "$original" > "$secret_file"
check "$(send "evt_rot_gone_$run" '{"n":4}' "$new")" 401 "secret removed from the file is refused at once"

# 4. a third party that keeps failing: retries, then dead; replay once fixed
id="evt_fail_$run"; key="$provider:$id"
target /_control "{\"fail\": [\"$key\"]}" >/dev/null
check "$(send "$id" '{"type":"order.created"}')" 202 "event accepted while the third party fails"
wait_status "$id" dead 300
check "$(sql "SELECT attempts FROM inbox WHERE provider = '$provider' AND event_id = '$id'")" "$max_attempts" "dead after MAX_DELIVERY_ATTEMPTS"
calls="$(stat_ "['attempts']['$key']")"
[ "$calls" -ge "$max_attempts" ] || { echo "FAIL  only $calls calls to the third party" >&2; exit 1; }
echo "ok    third party called $calls times (in-process retries inside each attempt)"
target /_control '{"fail": []}' >/dev/null
check "$(sql "SELECT replay_dead('$provider', '$id')")" 1 "replay_dead requeues it"
wait_status "$id" processed 180
check "$(stat_ "['deliveries']['$key']")" 1 "delivered once after the replay"

# 5. least privilege in the database
denied() { # denied <role> <sql> <what>
  local out; out="$(as_role "$1" "$2" || true)"
  grep -q 'permission denied' <<<"$out" || { echo "FAIL  $3: $1 was allowed ($out)" >&2; exit 1; }
  echo "ok    $3"
}
denied receiver "SELECT body FROM inbox LIMIT 1" "receiver cannot read bodies"
denied receiver "UPDATE inbox SET status = 'processed'" "receiver cannot update rows"
denied worker "DELETE FROM inbox" "worker cannot delete"
denied worker "UPDATE inbox SET body = ''" "worker cannot change a stored event"
denied worker "INSERT INTO inbox (provider, event_id, body, expires_at) VALUES ('x', 'y', '', now())" "worker cannot insert events"

echo "smoke test passed"
