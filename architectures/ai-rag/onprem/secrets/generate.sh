#!/bin/sh
# Creates every secret file this compose project needs, with random values. Existing files are kept,
# so running it again never changes a password a data volume already uses.
set -eu
cd "$(dirname "$0")"
umask 077

rand() { openssl rand -hex 32; }

new() { # new <file> <content>
  if [ -e "$1" ]; then echo "keep   $1"; else printf '%s\n' "$2" > "$1"; echo "create $1"; fi
}

# Vector store
new postgres_password    "$(rand)"
new db_ingest_password   "$(rand)"
new db_query_password    "$(rand)"

# Langfuse (tracing profile)
new langfuse_db_password      "$(rand)"
new langfuse_salt             "$(rand)"
new langfuse_encryption_key   "$(rand)" # 64 hex characters, as Langfuse requires
new langfuse_nextauth_secret  "$(rand)"
new langfuse_admin_password   "$(rand)"
new langfuse_public_key       "pk-lf-$(openssl rand -hex 16)"
new langfuse_secret_key       "sk-lf-$(openssl rand -hex 16)"
new clickhouse_password       "$(rand)"
new valkey_password           "$(rand)"
new s3_access_key             "$(openssl rand -hex 10)"
new s3_secret_key             "$(rand)"

# Derived files, rebuilt from the values above.
printf 'Authorization=Basic %s\n' \
  "$(printf '%s:%s' "$(cat langfuse_public_key)" "$(cat langfuse_secret_key)" | openssl base64 -A)" > otlp_headers
echo "write  otlp_headers"

cat > s3_config.json <<JSON
{"identities": [{"name": "langfuse",
  "credentials": [{"accessKey": "$(cat s3_access_key)", "secretKey": "$(cat s3_secret_key)"}],
  "actions": ["Read", "Write", "List", "Tagging", "Admin"]}]}
JSON
echo "write  s3_config.json"

# Containers run as their own non-root users and read these through bind mounts.
chmod 0644 ./*_password ./*_key ./langfuse_salt ./langfuse_nextauth_secret otlp_headers s3_config.json
