#!/bin/sh
# Creates the secret files this compose project needs, with random values. Existing files are kept.
set -eu
cd "$(dirname "$0")"
umask 077

new() { # new <file> <content>
  if [ -e "$1" ]; then echo "keep   $1"; else printf '%s\n' "$2" > "$1"; echo "create $1"; fi
}

new form_hmac_key "$(openssl rand -hex 32)"

# The forms container runs as a non-root user and reads this through a bind mount.
chmod 0644 form_hmac_key
