#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

scenario=${1:-}
case "$scenario" in single-api-vm|regional-checkout|planned-sql) ;; *) echo 'Select a lab scenario.' >&2; exit 2 ;; esac
: "${LAB_PUBLIC_HOST:?Use the shared HTTPS hostname in the runbook}"
: "${LAB_WRITE_KEY:?Set the Azure lab checkout code}"
[[ "$LAB_PUBLIC_HOST" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ && "$LAB_PUBLIC_HOST" == *.* ]]
if [[ -n "${TF_VAR_write_access_sha256:-}" ]]; then
  # Use string anchors so an internal line break still fails the comparison.
  expected_hash=$(jq -nr --arg digest "$TF_VAR_write_access_sha256" '$digest | gsub("\\A\\s+|\\s+\\z"; "")')
  actual_hash=$(printf '%s' "$LAB_WRITE_KEY" | openssl dgst -sha256 | awk '{print $NF}')
  if [[ "$actual_hash" != "$expected_hash" ]]; then
    echo 'LAB_WRITE_KEY does not match the provisioned hash.' >&2
    exit 1
  fi
fi
public_url="https://$LAB_PUBLIC_HOST"

outputs=$(terraform -chdir=infra output -json)
regions=$(jq -cer '.regions.value' <<< "$outputs")
dns_profile=$(jq -er '.traffic_manager.value.fqdn' <<< "$outputs")
sql_group=$(jq -er '.database.value.failover_group' <<< "$outputs")
original=$(jq -er '.database.value.original_region' <<< "$outputs")
[[ "$original" == eastus2 ]]
standby=centralus

region_value() { jq -er --arg region "$1" --arg field "$2" '.[$region][$field]' <<< "$regions"; }
sql_role() {
  az sql failover-group show --name "$sql_group" \
    --resource-group "$(region_value "$1" resource_group)" --server "$(region_value "$1" sql_server)" \
    --query replicationRole -o tsv --only-show-errors
}
promote() {
  az sql failover-group set-primary --name "$sql_group" \
    --resource-group "$(region_value "$1" resource_group)" --server "$(region_value "$1" sql_server)" \
    -o none --only-show-errors
}

node --input-type=module - "$LAB_PUBLIC_HOST" "$dns_profile" <<'NODE'
import { resolveCname } from 'node:dns/promises';
const [hostname, target] = process.argv.slice(2);
const canonical = value => value.toLowerCase().replace(/\.$/, '');
if (!(await resolveCname(hostname)).map(canonical).includes(canonical(target))) {
  throw new Error('The shared hostname must point to this lab Traffic Manager profile.');
}
NODE

for expected in "$original" "$standby"; do
  curl --fail --silent --show-error --max-time 12 "https://$(region_value "$expected" hostname)/api/status" |
    jq -e --arg region "$expected" '.region == $region and .regionalApi and .checkoutReady' >/dev/null
done
curl --fail --silent --show-error --max-time 12 "$public_url/api/status" |
  jq -e --arg region "$original" '.region == $region and .checkoutReady' >/dev/null
[[ "$(sql_role "$original")" == Primary ]]

evidence=${EVIDENCE_DIR:-$root/evidence}
mkdir -p "$evidence"
ledger="$evidence/checkout.jsonl"
events="$evidence/events.jsonl"
: > "$ledger"
: > "$events"
observer=
fault_selection=
autoscale_changed=false
sql_changed=false
api_group=$(region_value "$original" resource_group)
vmss=$(region_value "$original" vmss)
autoscale="$vmss-autoscale"

utc() { date -u '+%Y-%m-%dT%H:%M:%SZ'; }
event() {
  jq -cn --arg event "$1" --arg at "$(utc)" --arg scenario "$scenario" \
    '{kind:"event",event:$event,at:$at,scenario:$scenario}' >> "$events"
}
cleanup() {
  local result=$?
  trap - EXIT
  if [[ -n "$observer" ]]; then kill "$observer" 2>/dev/null || true; wait "$observer" 2>/dev/null || true; fi
  if [[ -n "$fault_selection" ]]; then
    if ./scripts/fault-api.sh "$original" restore "$fault_selection" >> "$evidence/fault-actions.log"; then
      event api_fault_restored
    else
      echo 'Explicit API restoration failed. Check the scale set and the lab auto-recovery timers.' >&2
      result=1
    fi
  fi
  if [[ "$autoscale_changed" == true ]]; then
    if az monitor autoscale update --resource-group "$api_group" --name "$autoscale" --enabled true -o none --only-show-errors; then
      event api_autoscale_restored
    else
      echo 'Restore the lab API autoscale setting manually.' >&2
      result=1
    fi
  fi
  if [[ "$sql_changed" == true ]]; then
    if [[ "$(sql_role "$original")" == Primary ]]; then
      event sql_original_writer_verified
    elif [[ "$(sql_role "$standby")" == Primary ]] && promote "$original" && [[ "$(sql_role "$original")" == Primary ]]; then
      event sql_planned_failback_confirmed
    else
      echo 'SQL failback requires operator attention. Follow the failback runbook.' >&2
      result=1
    fi
  fi
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

export TRAFFIC_PROFILE="$dns_profile" LAB_FRESH_CONNECTIONS=1
node scripts/observe.mjs "$public_url" 1500 > "$ledger" &
observer=$!

# Use orders started in a later UTC second so a pre-fault request cannot count as recovery.
wait_for_order() {
  local region=$1 after=$2 excluded=${3:-} deadline
  deadline=$((SECONDS+180))
  while (( SECONDS < deadline )); do
    if jq -Rsec --arg region "$region" --arg after "$after" --arg excluded "$excluded" '
      split("\n") | map(fromjson?) |
      first(.[] | select(.kind == "sample" and (.at[0:19] > $after[0:19]) and
        .checkout.acknowledged and .checkout.region == $region and
        (.checkout.instance // "") != "" and ($excluded == "" or .checkout.instance != $excluded))) // empty
    ' "$ledger"; then return 0; fi
    kill -0 "$observer" 2>/dev/null
    sleep 3
  done
  echo "No qualifying checkout in $region within three minutes." >&2
  return 1
}

event baseline_started
wait_for_order "$original" "$(utc)" > "$evidence/baseline-order.json"
recovery_region="$original"
excluded=
case "$scenario" in
  single-api-vm|regional-checkout)
    instances=$(az vmss list-instances --resource-group "$api_group" --name "$vmss" -o json --only-show-errors)
    [[ "$(jq -er 'length' <<< "$instances")" -ge 2 ]]
    if [[ "$scenario" == regional-checkout ]]; then
      enabled=$(az monitor autoscale show --resource-group "$api_group" --name "$autoscale" --query enabled -o tsv --only-show-errors)
      if [[ "$enabled" == true ]]; then
        autoscale_changed=true
        az monitor autoscale update --resource-group "$api_group" --name "$autoscale" --enabled false -o none --only-show-errors
        event api_autoscale_paused
      fi
      fault_selection=all
      recovery_region="$standby"
    else
      fault_selection=$(jq -er '.[0].instanceId' <<< "$instances")
    fi
    action_requested_at=$(utc)
    event api_fault_requested
    ./scripts/fault-api.sh "$original" fail "$fault_selection" | tee "$evidence/fault-actions.log"
    confirmation=$(awk -F'|' '/^CHECKOUT_DRILL_OK\|/ { stamp=$2; instance=$3 } END { if (stamp) print stamp "|" instance }' "$evidence/fault-actions.log")
    [[ -n "$confirmation" ]]
    fault_at=${confirmation%|*}
    if [[ "$scenario" == single-api-vm ]]; then excluded=${confirmation#*|}; fi
    event api_fault_confirmed
    ;;
  planned-sql)
    sql_changed=true
    action_requested_at=$(utc)
    event sql_promotion_requested
    promote "$standby"
    [[ "$(sql_role "$standby")" == Primary ]]
    fault_at=$(utc)
    event sql_promotion_confirmed
    ;;
esac

wait_for_order "$recovery_region" "$fault_at" "$excluded" > "$evidence/recovering-order.json"
event checkout_recovered
kill "$observer" 2>/dev/null || true
wait "$observer" 2>/dev/null || true
observer=
node scripts/reconcile.mjs "$ledger" "$public_url" | tee "$evidence/reconciliation.json"
jq -n --arg scenario "$scenario" --arg restored_region "$recovery_region" --arg fault_confirmed_at "$fault_at" \
  --arg requested_at "$action_requested_at" --slurpfile ledger "$ledger" --slurpfile sample "$evidence/recovering-order.json" \
  '{scenario:$scenario, region:$restored_region, action_requested_at:$requested_at, fault_confirmed_at:$fault_confirmed_at,
    first_browse_on_standby: (if $scenario == "regional-checkout" then
      (first($ledger[] | select(.at[0:19] >= $requested_at[0:19] and .browse.status == 200 and .browse.region == $restored_region) | .at) // null)
      else null end),
    first_observed_confirmed_checkout:$sample[0].checkout.completedAt, client_dns_answer:$sample[0].resolved}' \
  | tee "$evidence/result.json"
