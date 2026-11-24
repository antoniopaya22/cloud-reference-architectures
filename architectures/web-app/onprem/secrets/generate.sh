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

new postgres_password       "$(rand)"
new db_app_password         "$(rand)"
new keycloak_db_password    "$(rand)"
new keycloak_admin_password "$(rand)"
new session_secret          "$(rand)"
new valkey_app_password     "$(rand)"

# The ACL file carries the app user's password; rebuild it from valkey_app_password.
cat > valkey_acl <<ACL
user default off
user healthcheck on nopass -@all +ping
user app on >$(cat valkey_app_password) ~* &* +@all -@dangerous
ACL
echo "write  valkey_acl"

# Containers run as their own non-root users and read these through bind mounts.
chmod 0644 postgres_password db_app_password keycloak_db_password keycloak_admin_password \
  session_secret valkey_app_password valkey_acl
