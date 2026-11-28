#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
info=$(terraform -chdir="$root/infra" output -json bootstrap)
group=$(jq -er '.resource_group' <<< "$info")
vm=$(jq -er '.vm' <<< "$info")
result=$(az vm run-command invoke --resource-group "$group" --name "$vm" \
  --command-id RunShellScript --scripts \
  'set -eu; timeout 480 cloud-init status --wait; test -f /var/lib/checkout-sql-ready; echo SQL_BOOTSTRAP_OK' \
  --query 'value[0].message' --output tsv --only-show-errors)
if ! grep -qx 'SQL_BOOTSTRAP_OK' <<< "$result"; then
  printf '%s\n' "$result" >&2
  printf '%s\n' 'Inspect cloud-init-output.log on the temporary SQL bootstrap VM.' >&2
  exit 1
fi
printf '%s\n' 'SQL initialization finished.'
