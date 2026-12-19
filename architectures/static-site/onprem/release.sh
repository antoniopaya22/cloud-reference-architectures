#!/bin/sh
# Publishes, switches and rolls back releases of the site under ./site, which Caddy serves read-only.
#   ./release.sh publish <build-dir> [<id>]   copy hashed assets, add releases/<id>, switch to it
#   ./release.sh rollback <id>                switch back to an existing release
#   ./release.sh list                         releases, newest first; * marks the live one
#   ./release.sh prune <keep>                 delete all but the <keep> newest releases (never the live one)
# The switch is a rename of the "current" symlink: atomic, so every request sees one release or the other.
set -eu
cd "$(dirname "$0")/site"
assets="${ASSETS_DIR:-assets}"

live() { readlink current 2>/dev/null | sed 's#^releases/##'; }

switch() {
  ln -sfn "releases/$1" .current.tmp
  mv -T .current.tmp current
  echo "live release: $1"
}

# Release ids, newest first (ids never contain spaces or newlines).
by_age() { ls -1t releases 2>/dev/null; }

case "${1:-}" in
  publish)
    src="$(cd "${2:?usage: release.sh publish <build-dir> [<id>]}" && pwd)"
    id="${3:-$(date -u +%Y%m%d%H%M%S)}"
    case "$id" in *[!A-Za-z0-9._-]* | "" | .*) echo "invalid release id: $id" >&2; exit 1 ;; esac
    [ ! -e "releases/$id" ] || { echo "release $id exists: releases are immutable" >&2; exit 1; }
    mkdir -p "$assets" releases
    # 1. hashed assets first: new names are added, nothing is deleted, so pages of older releases keep working.
    [ ! -d "$src/$assets" ] || cp -R "$src/$assets/." "$assets/"
    # 2. everything else into a staging folder, renamed into place once complete.
    rm -rf "releases/.$id.tmp" && mkdir "releases/.$id.tmp"
    (cd "$src" && tar --exclude="./$assets" -cf - .) | (cd "releases/.$id.tmp" && tar -xf -)
    chmod -R a+rX "$assets" "releases/.$id.tmp"
    mv "releases/.$id.tmp" "releases/$id"
    # 3. switch.
    switch "$id"
    ;;
  rollback)
    id="${2:?usage: release.sh rollback <id>}"
    [ -d "releases/$id" ] || { echo "no release $id" >&2; exit 1; }
    switch "$id"
    ;;
  list)
    current="$(live)"
    by_age | while read -r r; do
      if [ "$r" = "$current" ]; then echo "* $r"; else echo "  $r"; fi
    done
    ;;
  prune)
    keep="${2:?usage: release.sh prune <keep>}"
    current="$(live)"
    by_age | tail -n +"$((keep + 1))" | while read -r r; do
      [ "$r" = "$current" ] || { rm -rf "releases/$r"; echo "deleted $r"; }
    done
    ;;
  *)
    sed -n '2,8p' "$0"
    exit 1
    ;;
esac
