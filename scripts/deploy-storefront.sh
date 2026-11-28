#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
target=${1:-}
case "$target" in
  eastus2|centralus|both) ;;
  *) echo "Usage: $0 eastus2|centralus|both" >&2; exit 2 ;;
esac
regions=$(terraform -chdir="$root/infra" output -json regions)
package_dir=$(mktemp -d)
trap 'rm -f "$package_dir/storefront.zip"; rmdir "$package_dir"' EXIT
(cd "$root/app/storefront" && zip -q -r "$package_dir/storefront.zip" server.mjs package.json public)

for region in centralus eastus2; do
  if [ "$target" != both ] && [ "$target" != "$region" ]; then continue; fi
  group=$(jq -er --arg r "$region" '.[$r].resource_group' <<< "$regions")
  app=$(jq -er --arg r "$region" '.[$r].web_app' <<< "$regions")
  host=$(jq -er --arg r "$region" '.[$r].hostname' <<< "$regions")
  az webapp deploy --resource-group "$group" --name "$app" --type zip \
    --src-path "$package_dir/storefront.zip" --only-show-errors --output none
  printf 'Deployed %s. Verify catalog at https://%s/api/catalog\n' "$region" "$host"
done
