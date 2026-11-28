#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
region=${1:-}
case "$region" in eastus2|centralus) ;; *) echo 'Choose eastus2 or centralus.' >&2; exit 2 ;; esac

regions=$(terraform -chdir="$root/infra" output -json regions)
group=$(jq -er --arg r "$region" '.[$r].resource_group' <<< "$regions")
set_name=$(jq -er --arg r "$region" '.[$r].vmss' <<< "$regions")
tag=$(az vmss show --resource-group "$group" --name "$set_name" --query tags.workload -o tsv --only-show-errors)
[[ "$tag" == black-friday-checkout-lab ]]
instances=$(az vmss list-instances --resource-group "$group" --name "$set_name" -o json --only-show-errors)
if [[ "$(jq -er 'length' <<< "$instances")" -lt 2 ]]; then
  echo 'This rollout needs at least two API instances in the region.' >&2
  exit 1
fi

verify_instance() {
  local id=$1 response
  response=$(az vmss run-command invoke --resource-group "$group" --name "$set_name" \
    --instance-id "$id" --command-id RunShellScript --scripts \
    'set -eu; timeout 240 cloud-init status --wait >/dev/null; curl -fsS --retry 8 --retry-all-errors --max-time 8 http://127.0.0.1:8080/readyz >/dev/null; echo API_READY' \
    --query 'value[0].message' -o tsv --only-show-errors)
  grep -qx 'API_READY' <<< "$response"
}

ids=$(jq -er '.[] | .instanceId' <<< "$instances")
for id in $ids; do
  [[ "$id" =~ ^[0-9]+$ ]]
  verify_instance "$id"
done
pending=$(jq -r '.[] | select(.latestModelApplied == false) | .instanceId' <<< "$instances")
for id in $pending; do
  [[ "$id" =~ ^[0-9]+$ ]]
  printf 'Updating the %s checkout API instance %s\n' "$region" "$id"
  az vmss update-instances --resource-group "$group" --name "$set_name" \
    --instance-ids "$id" --only-show-errors -o none
  az vmss reimage --resource-group "$group" --name "$set_name" \
    --instance-ids "$id" --only-show-errors -o none
  verify_instance "$id"
done
