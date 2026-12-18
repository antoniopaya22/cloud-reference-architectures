#!/usr/bin/env bash
# End-to-end check against a running stack: a PNG and a PDF with text must end `done` with that text,
# the EICAR test string must end `rejected`, and a disallowed type must be refused.
# Needs curl and ImageMagick (convert). Reads DOMAIN, HTTPS_PORT and S3_PUBLIC_URL from .env.
set -euo pipefail
cd "$(dirname "$0")"
set -a; . ./.env; set +a

port="${HTTPS_PORT:-443}"
api="https://${DOMAIN:-localhost}:${port}"
s3_host="$(echo "${S3_PUBLIC_URL}" | sed -E 's#https?://([^:/]+).*#\1#')"
# -k: Caddy's internal CA on localhost. --resolve: works without DNS for the two host names.
curl_() { curl -sSk --resolve "${DOMAIN:-localhost}:${port}:127.0.0.1" --resolve "${s3_host}:${port}:127.0.0.1" "$@"; }
json() { python3 -c "import json,sys; print(json.load(sys.stdin)$1)"; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
convert -size 900x200 xc:white -pointsize 48 -fill black -annotate +30+120 'Invoice 4711 total 99 EUR' "$work/doc.png"
convert "$work/doc.png" "$work/doc.pdf"
printf '%s' 'X5O!P%@AP[4\PZX54(P^)7CC)7}$EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*' > "$work/eicar.png"

upload() { # upload <file> <content type> → prints file_id
  local size resp id url code
  size="$(stat -c %s "$1")"
  resp="$(curl_ -X POST "$api/uploads" -H 'content-type: application/json' \
    -d "{\"filename\":\"$(basename "$1")\",\"content_type\":\"$2\",\"size\":$size}")"
  id="$(echo "$resp" | json '["file_id"]')"
  url="$(echo "$resp" | json '["upload"]["url"]')"
  code="$(curl_ -o /dev/null -w '%{http_code}' -X PUT "$url" -H "content-type: $2" --data-binary "@$1")"
  [ "$code" = 200 ] || { echo "PUT $1 returned $code" >&2; exit 1; }
  curl_ -o /dev/null -X POST "$api/uploads/$id/confirm"
  echo "$id"
}

wait_for() { # wait_for <file_id> <expected status>
  local status=""
  for _ in $(seq 60); do
    status="$(curl_ "$api/uploads/$1" | json '["status"]')"
    case "$status" in done|rejected|review|failed) break ;; esac
    sleep 2
  done
  echo "$1: $status"
  [ "$status" = "$2" ] || { curl_ "$api/uploads/$1"; echo; exit 1; }
}

png="$(upload "$work/doc.png" image/png)"
pdf="$(upload "$work/doc.pdf" application/pdf)"
eicar="$(upload "$work/eicar.png" image/png)"

wait_for "$png" done
wait_for "$pdf" done
wait_for "$eicar" rejected
curl_ "$api/uploads/$png" | json '["text"]' | grep -q 4711 || { echo "OCR text missing" >&2; exit 1; }
curl_ "$api/uploads/$eicar" | json '["threat"]'

code="$(curl_ -o /dev/null -w '%{http_code}' -X POST "$api/uploads" -H 'content-type: application/json' \
  -d '{"filename":"x.exe","content_type":"application/x-msdownload","size":10}')"
[ "$code" = 400 ] || { echo "disallowed type returned $code" >&2; exit 1; }
code="$(curl_ -o /dev/null -w '%{http_code}' "$api/uploads/00000000-0000-0000-0000-000000000000")"
[ "$code" = 404 ] || { echo "unknown id returned $code" >&2; exit 1; }

echo "smoke test passed"
