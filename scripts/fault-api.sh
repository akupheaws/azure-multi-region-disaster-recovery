#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
region=${1:-}
action=${2:-}
selection=${3:-}
case "$region" in eastus2|centralus) ;; *) echo "Choose eastus2 or centralus." >&2; exit 2 ;; esac
case "$action" in fail|restore) ;; *) echo "Choose fail or restore." >&2; exit 2 ;; esac
if [[ "$selection" != all && ! "$selection" =~ ^[0-9]+$ ]]; then
  echo "Supply the instance ID or the word all." >&2
  exit 2
fi

regions=$(terraform -chdir="$root/infra" output -json regions)
group=$(jq -er --arg r "$region" '.[$r].resource_group' <<< "$regions")
set_name=$(jq -er --arg r "$region" '.[$r].vmss' <<< "$regions")
tag=$(az vmss show --resource-group "$group" --name "$set_name" --query tags.workload -o tsv --only-show-errors)
if [ "$tag" != 'black-friday-checkout-lab' ]; then
  echo "The selected scale set is outside the checkout lab." >&2
  exit 1
fi

if [ "$selection" = all ]; then
  ids=$(az vmss list-instances --resource-group "$group" --name "$set_name" \
    --query '[].instanceId' --output tsv --only-show-errors)
else
  ids=$selection
fi
if [ -z "$ids" ]; then echo "No instances found." >&2; exit 1; fi

if [ "$action" = fail ]; then
  remote='set -eu
systemctl stop checkout-lab-auto-recover.timer 2>/dev/null || true
install -d -m 0755 /run/checkout-lab
systemd-run --quiet --unit=checkout-lab-auto-recover --on-active=10m /usr/bin/rm -f /run/checkout-lab/unavailable
touch /run/checkout-lab/unavailable
printf "CHECKOUT_DRILL_OK|%s|%s\n" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(hostname)"'
else
  remote='set -eu
rm -f /run/checkout-lab/unavailable
systemctl stop checkout-lab-auto-recover.timer 2>/dev/null || true
printf "CHECKOUT_DRILL_OK|%s|%s\n" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(hostname)"'
fi

failure=0
for id in $ids; do
  [[ "$id" =~ ^[0-9]+$ ]] || { echo "Invalid instance ID." >&2; exit 1; }
  printf '%s %s %s instance %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$action" "$region" "$id"
  if ! result=$(az vmss run-command invoke --resource-group "$group" --name "$set_name" \
    --instance-id "$id" --command-id RunShellScript --scripts "$remote" \
    --query 'value[0].message' --output tsv --only-show-errors) ||
    ! grep -q 'CHECKOUT_DRILL_OK' <<< "$result"; then
    printf 'Instance %s did not confirm its change. Check the Azure operation and restore affected instances.\n' "$id" >&2
    failure=1
  else
    grep -E '^CHECKOUT_DRILL_OK\|[0-9TZ:-]+\|[A-Za-z0-9._-]+$' <<< "$result" || true
  fi
done
exit "$failure"
