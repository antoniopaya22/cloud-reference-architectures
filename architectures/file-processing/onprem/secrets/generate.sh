#!/bin/sh
# Creates every secret file this compose project needs, with random values. Existing files are kept,
# so running it again never changes a password or key that a data volume already uses.
set -eu
cd "$(dirname "$0")"
umask 077
chmod 0700 .

rand() { openssl rand -hex 32; }

new() { # new <file> <content>
  if [ -e "$1" ]; then echo "keep   $1"; else printf '%s\n' "$2" > "$1"; echo "create $1"; fi
}

new postgres_password    "$(rand)"
new db_api_password      "$(rand)"
new db_worker_password   "$(rand)"
new garage_rpc_secret    "$(rand)" # 32 bytes, hex: the format Garage requires
new garage_admin_token   "$(rand)"
new garage_metrics_token "$(rand)"
# S3 keys as <access key id>:<secret>, in Garage's own format (GK + 24 hex characters, 64 hex characters);
# garage-init imports them and grants each one only what its service needs.
new s3_api_key    "GK$(openssl rand -hex 12):$(rand)"
new s3_worker_key "GK$(openssl rand -hex 12):$(rand)"

# Containers run as their own non-root users and read these through bind mounts. The directory stays 0700,
# so only the host user who owns it can list or read them.
chmod 0644 postgres_password db_api_password db_worker_password garage_rpc_secret garage_admin_token \
  garage_metrics_token s3_api_key s3_worker_key
