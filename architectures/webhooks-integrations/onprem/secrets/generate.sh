#!/bin/sh
# Creates every secret file this compose project needs, with random values. Existing files are kept,
# so running it again never changes a password or a signing secret already in use.
#   WEBHOOK_PROVIDERS=stripe,github ./secrets/generate.sh    (defaults to WEBHOOK_PROVIDERS in ../.env, else "example")
set -eu
cd "$(dirname "$0")"
umask 077
chmod 0700 .

if [ -z "${WEBHOOK_PROVIDERS:-}" ] && [ -f ../.env ]; then
  WEBHOOK_PROVIDERS="$(sed -n 's/^WEBHOOK_PROVIDERS=//p' ../.env | tail -n 1)"
fi
providers="$(printf '%s' "${WEBHOOK_PROVIDERS:-example}" | tr ',' ' ')"

rand() { openssl rand -hex 32; }

new() { # new <file> <content>
  if [ -e "$1" ]; then echo "keep   $1"; else printf '%s\n' "$2" > "$1"; echo "create $1"; fi
}

new postgres_password    "$(rand)"
new db_receiver_password "$(rand)"
new db_worker_password   "$(rand)"

# One signing secret per provider, in the Standard Webhooks format (whsec_ + base64 of 32 random bytes).
# Most providers issue their own: replace the file's content with theirs. To rotate, put the new secret
# first and keep the old one after a space until the provider has switched; then remove the old one.
mkdir -p signing
for p in $providers; do
  case "$p" in
    *[!a-z0-9-]* | [!a-z]*) echo "invalid provider name: $p" >&2; exit 1 ;;
  esac
  new "signing/$p" "whsec_$(openssl rand -base64 32)"
done

# Containers run as their own non-root users and read these through bind mounts. ./secrets stays 0700,
# so only the host user who owns it can list or read them.
chmod 0644 postgres_password db_receiver_password db_worker_password signing/*
chmod 0755 signing
