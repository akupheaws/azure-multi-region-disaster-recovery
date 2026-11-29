#!/usr/bin/env bash
set -euo pipefail
umask 077

root=$(cd "$(dirname "$0")/.." && pwd)
tf() { terraform -chdir="$root/infra" "$@"; }
checksum() { openssl dgst -sha256 "$1" | awk '{print $NF}'; }

: "${AZURE_STATE_ACCOUNT:?Set AZURE_STATE_ACCOUNT from ci-bootstrap}"
: "${TF_VAR_prefix:?Set LAB_PREFIX from ci-bootstrap}"
: "${ARM_SUBSCRIPTION_ID:?Set the lab subscription}"
[[ "$AZURE_STATE_ACCOUNT" =~ ^[a-z0-9]{3,24}$ && "$TF_VAR_prefix" =~ ^[a-z][a-z0-9]{4,17}$ ]]
export TF_VAR_subscription_id="$ARM_SUBSCRIPTION_ID"
export TF_VAR_use_bootstrapped_groups=true
export TF_IN_AUTOMATION=true
export ARM_USE_OIDC=true
export ARM_USE_CLI=false

prepare_backend() {
  if [[ -e "$root/infra/terraform.tfstate" || -e "$root/infra/terraform.tfstate.d" ]]; then
    echo 'This checkout contains standalone Terraform state. Use a clean checkout for the CI backend.' >&2
    exit 1
  fi
  cp "$root/infra/ci/backend.tf.example" "$root/infra/zz_ci_backend.tf"
  tf init -input=false -no-color -lockfile=readonly \
    -backend-config="storage_account_name=$AZURE_STATE_ACCOUNT" \
    -backend-config="key=$TF_VAR_prefix/workload.tfstate"
}

storage() {
  az storage blob "$@" --auth-mode login --account-name "$AZURE_STATE_ACCOUNT" \
    --container-name tfplans --only-show-errors --output none
}

check_destroy_target() {
  local target group server_id rg sql server_exists role
  # An interrupted apply can leave resources in state without complete outputs.
  target=$(tf show -json | jq -r '
    .values.root_module.resources[]?
    | select(.address == "azurerm_mssql_failover_group.checkout")
    | [.values.name, .values.server_id] | @tsv
  ')
  if [[ -z "$target" ]]; then return; fi
  IFS=$'\t' read -r group server_id <<< "$target"
  if [[ -z "$group" || ! "$server_id" =~ ^/subscriptions/([^/]+)/resourceGroups/([^/]+)/providers/Microsoft\.Sql/servers/([^/]+)$ || "${BASH_REMATCH[1]}" != "$ARM_SUBSCRIPTION_ID" ]]; then
    echo 'The SQL failover group in state does not identify the original server in this subscription.' >&2
    return 1
  fi
  rg=${BASH_REMATCH[2]}
  sql=${BASH_REMATCH[3]}
  server_exists=$(az sql server list --resource-group "$rg" -o json --only-show-errors |
    jq -r --arg server "$sql" 'any(.[]; .name == $server)')
  if [[ "$server_exists" == false ]]; then return; fi
  role=$(az sql failover-group list --resource-group "$rg" --server "$sql" -o json --only-show-errors |
    jq -r --arg group "$group" 'first(.[] | select(.name == $group) | .replicationRole // "unknown") // empty')
  if [[ -n "$role" && "$role" != Primary ]]; then
    echo 'Restore the original SQL writer before decommissioning the lab.' >&2
    exit 1
  fi
}

summarize() {
  local action=$1 plan=$2 changes=$3 destination
  destination=${GITHUB_STEP_SUMMARY:-/dev/stdout}
  tf show -json "$plan" | jq -r --arg action "$action" --arg commit "${GITHUB_SHA:-local}" '
    "## Terraform " + $action,
    "",
    "Revision: " + $commit,
    "",
    "| Change | Resource |",
    "| --- | --- |",
    ((.resource_changes // [])[] |
      select(.mode == "managed" and .change.actions != ["no-op"]) |
      "| " + (.change.actions | join(" then ")) + " | \u0060" + .address + "\u0060 |"),
    ""
  ' >> "$destination"
  printf 'Managed resource changes: %s\n' "$changes" >> "$destination"
}

command=${1:-}
if [[ "$command" == init ]]; then
  prepare_backend
  exit 0
fi

: "${GITHUB_RUN_ID:?Run plan and apply from GitHub Actions}"
: "${GITHUB_RUN_ATTEMPT:?Missing run attempt}"
: "${GITHUB_OUTPUT:?Missing GitHub output path}"

action=${2:-}
case "$action" in provision|decommission) ;; *) echo 'Choose provision or decommission.' >&2; exit 2 ;; esac
scratch=$(mktemp -d "${RUNNER_TEMP:-/tmp}/northline-plan.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
plan="$scratch/workload.tfplan"

case "$command" in
  plan)
    if [[ "$action" == decommission && "${CONFIRM_LAB_REMOVAL:-}" != true ]]; then
      echo 'Select the decommission confirmation in the workflow dispatch.' >&2
      exit 2
    fi
    prepare_backend
    flags=()
    if [[ "$action" == provision ]]; then
      bootstrap=${3:-false}
      [[ "$bootstrap" == true || "$bootstrap" == false ]]
      flags+=("-var=bootstrap_sql=$bootstrap")
    else
      check_destroy_target
      flags+=("-destroy")
    fi

    plan_status=0
    tf plan -input=false -no-color -lock-timeout=5m -detailed-exitcode -out="$plan" "${flags[@]}" > "$scratch/plan.log" 2>&1 || plan_status=$?
    if [[ "$plan_status" != 0 && "$plan_status" != 2 ]]; then
      awk '/^Error:/ { remaining = 12 } remaining > 0 { print; remaining-- }' "$scratch/plan.log" >&2
      echo 'Terraform failed to create the plan.' >&2
      exit 1
    fi

    if [[ "$action" == decommission ]]; then
      tf show -json "$plan" | jq -e '[.resource_changes[]? | select(.type == "azurerm_resource_group" and (.change.actions | index("delete")))] | length == 0' >/dev/null || {
        echo 'This state still manages resource groups. Use the dedicated CI workload state.' >&2
        exit 1
      }
    fi
    changes=$(tf show -json "$plan" | jq -er '[.resource_changes[]? | select(.mode == "managed" and .change.actions != ["no-op"])] | length')
    summarize "$action" "$plan" "$changes"
    printf 'has_changes=%s\n' "$([[ "$plan_status" == 2 ]] && echo true || echo false)" >> "$GITHUB_OUTPUT"
    if [[ "$plan_status" == 0 ]]; then exit 0; fi

    blob="$TF_VAR_prefix/$GITHUB_RUN_ID/$GITHUB_RUN_ATTEMPT/$action.tfplan"
    digest=$(checksum "$plan")
    storage upload --name "$blob" --file "$plan" --overwrite false
    printf 'blob=%s\nsha256=%s\n' "$blob" "$digest" >> "$GITHUB_OUTPUT"
    ;;
  apply)
    blob=${3:-}
    digest=${4:-}
    expected="$TF_VAR_prefix/$GITHUB_RUN_ID/"
    [[ "$blob" == "$expected"* && "$blob" == */"$action.tfplan" && "$digest" =~ ^[a-f0-9]{64}$ ]]
    relative=${blob#"$expected"}
    [[ "${relative%/*}" =~ ^[0-9]+$ ]]
    prepare_backend
    storage download --name "$blob" --file "$plan"
    if [[ "$(checksum "$plan")" != "$digest" ]]; then
      echo 'The saved plan checksum does not match the reviewed plan.' >&2
      exit 1
    fi
    if [[ "$action" == decommission ]]; then check_destroy_target; fi
    tf apply -input=false -no-color -lock-timeout=5m "$plan"
    ;;
  *)
    echo 'Usage: ci-terraform.sh init | plan <action> [bootstrap] | apply <action> <blob> <sha256>' >&2
    exit 2
    ;;
esac
