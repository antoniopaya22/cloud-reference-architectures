#!/usr/bin/env bash
# Runs every quality gate on one platform folder of a case, the same way CI does.
#   scripts/check.sh architectures/serverless-api/aws
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
dir="${1:?usage: scripts/check.sh architectures/<case>/<platform>}"
cd "$root/$dir"

step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

step "fmt"
terraform fmt -check -recursive .

if [ -d stack ]; then
  step "stack: init + validate + test"
  (cd stack && terraform init -backend=false -input=false >/dev/null && terraform validate && terraform test)
fi

for env in environments/*/; do
  [ -d "$env" ] || continue
  step "${env%/}: init + validate"
  (cd "$env" && terraform init -backend=false -input=false >/dev/null && terraform validate)
done

if command -v tflint >/dev/null; then
  step "tflint"
  tflint --init --config "$root/.tflint.hcl" >/dev/null
  for d in stack environments/*/; do
    [ -d "$d" ] || continue
    tflint --config "$root/.tflint.hcl" --chdir "$d"
  done
else
  echo "tflint not installed, skipping"
fi

if command -v checkov >/dev/null; then
  step "checkov"
  checkov --config-file "$root/.checkov.yaml" -d .
else
  echo "checkov not installed, skipping"
fi

printf '\n\033[32mall gates passed for %s\033[0m\n' "$dir"
