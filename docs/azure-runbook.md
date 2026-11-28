# Deploy and measure the Azure lab

Use a dedicated Azure test subscription or designated lab scope. The defaults create two Premium App Service plans with two live workers each, two two-instance VM Scale Sets, two NAT gateways, a SQL writer and geo-replica, and logging. Review those costs and your quotas before applying. East US 2 and Central US are the Terraform regions. Check SKU availability and ensure Microsoft.Compute EncryptionAtHost is available and registered in the subscription. Keep the deployment brief when practicing the drill. [Azure pricing calculator](https://azure.microsoft.com/en-us/pricing/calculator/) · [App Service reliability](https://learn.microsoft.com/en-us/azure/reliability/reliability-app-service)

For pipeline-managed deployments, use the [GitHub Actions guide](github-actions.md). The Terraform apply commands below describe the standalone CLI path.

## 1. Provision and initialize

Use Terraform, an authenticated Azure CLI, Node.js 22+, `jq`, `zip`, and a valid RSA SSH public key. SSH access to the private VMs is blocked. Keep the access code and local Terraform state private.

~~~bash
az login
az account set --subscription '<your-lab-subscription>'

export TF_VAR_subscription_id="$(az account show --query id -o tsv)"
export TF_VAR_prefix='<globally-unique-5-to-18-character-prefix>'
export TF_VAR_ssh_public_key="$(cat /path/to/your-rsa-key.pub)"
export LAB_WRITE_KEY="$(openssl rand -hex 24)"
export TF_VAR_write_access_sha256="$(printf '%s' "$LAB_WRITE_KEY" | openssl dgst -sha256 | awk '{print $NF}')"

terraform -chdir=infra init
terraform -chdir=infra plan -var='bootstrap_sql=true' -out=lab.tfplan
terraform -chdir=infra apply lab.tfplan
./scripts/check-bootstrap.sh
./scripts/deploy-storefront.sh both
~~~

If bootstrap is still starting, rerun the check after cloud-init completes. From each direct Azure Web App hostname returned by `terraform -chdir=infra output -json regions`, confirm `/api/catalog`, `/traffic-ready`, and `/api/status` work. Place a test order with the same access code in the storefront. The public catalog should be accessible with no code.

Remove the temporary initialization VM after both regional stores confirm checkout. Keeping the Terraform default `bootstrap_sql=false` also prevents creation on subsequent normal applies.

~~~bash
terraform -chdir=infra plan -out=remove-bootstrap.tfplan
terraform -chdir=infra apply remove-bootstrap.tfplan
~~~

## 2. Use one real HTTPS hostname for the region switch

For a browser or load-test client to follow the Traffic Manager DNS answer at one TLS hostname, use a subdomain you control. Run `terraform -chdir=infra output -json traffic_manager` for the profile hostname and `terraform -chdir=infra output -json domain_verification` for the verification IDs. Add your public subdomain’s CNAME to the Traffic Manager hostname. Publish the corresponding `asuid` TXT record for the custom hostname as required by App Service.

In **Custom domains** for each Web App, add the same hostname and assign a valid SNI certificate for it. Import a customer-managed certificate into each App Service plan as appropriate. Verify the certificate and host binding against each origin before recording the drill. [Traffic Manager custom domains](https://learn.microsoft.com/en-us/azure/app-service/configure-domain-traffic-manager) · [App Service TLS bindings](https://learn.microsoft.com/en-us/azure/app-service/configure-ssl-bindings)

~~~bash
export LAB_PUBLIC_HOST='shop.your-domain.example'
export TRAFFIC_PROFILE="$(terraform -chdir=infra output -json traffic_manager | jq -r .fqdn)"

for origin in $(terraform -chdir=infra output -json regions | jq -r '.[].hostname'); do
  curl -fsS --connect-to "$LAB_PUBLIC_HOST:443:$origin:443" \
    "https://$LAB_PUBLIC_HOST/api/status"
  printf '\n'
done

curl -fsS "https://$LAB_PUBLIC_HOST/api/status"
~~~

Traffic Manager gives different results to clients as previous DNS responses expire. A direct regional hostname is useful for preflight, and the shared hostname exercises the actual browser or test path. [Traffic Manager DNS and failover](https://learn.microsoft.com/en-us/azure/traffic-manager/traffic-manager-monitoring)

## 3. Rehearse the Black Friday surge

Use `terraform -chdir=infra output -json load_testing` to find the Azure Load Testing resource. Import [the Locust script](../load/locustfile.py) there. Set `TARGET_HOST` to the public HTTPS storefront and provide `LAB_WRITE_KEY` through a test secret. Start with a small load to verify all checks, then ramp against your measured baseline. Record browse and checkout response codes, throughput, p95 latency, VMSS instance count, and App Service worker count. Use the platform autoscale run history to identify what changed and when. [Azure Load Testing parameters](https://learn.microsoft.com/en-us/azure/load-testing/how-to-parameterize-load-tests)

Start a separate observer outside the workload region. It samples the catalog and records orders acknowledged to the client. It also records the current DNS answer and the responding region and API instance.

~~~bash
mkdir -p evidence
node scripts/observe.mjs "https://$LAB_PUBLIC_HOST" 600 > evidence/checkout.jsonl
~~~

In a second terminal use the same subscription and Terraform state for the fault commands. Timestamp the injected fault and any operator action in UTC.

## 4. Run each failure separately

| Drill | Action | Measure |
|---|---|---|
| One API instance | Identify the actual instance IDs with `az vmss list-instances`. Use `./scripts/fault-api.sh eastus2 fail <instance-id>`. Restore it with the same command and `restore`. | The internal Azure Load Balancer begins sending new connections to healthy instances. Confirm the storefront still serves the original region and can commit orders. |
| Regional checkout tier | With the standby verified, run `./scripts/fault-api.sh eastus2 fail all`. | The primary Web App’s regional probe goes unhealthy when its local API is unreachable. Measure the DNS change and the first new confirmed order through the standby. Existing connections and cached DNS can take longer. |
| SQL writer switch | While Central US serves the storefront, promote its SQL replica using the command below. | Measure the time the SQL writer is unavailable and the first committed checkout after promotion. Compare the external acknowledgment ledger with the recovered database. |

The API fault markers auto-clear after ten minutes. Restore them explicitly after each drill. The regional drill affects your lab’s checkout service through all current instances and leaves the Azure platform in service. Repeat in the opposite direction after restoring healthy baselines.

Run a planned SQL failover first, while both databases are healthy. It synchronizes the replicas before switching roles.

~~~bash
regions="$(terraform -chdir=infra output -json regions)"
sql_group="$(terraform -chdir=infra output -json database | jq -r .failover_group)"
central_group="$(jq -r '.centralus.resource_group' <<< "$regions")"
central_sql="$(jq -r '.centralus.sql_server' <<< "$regions")"

az sql failover-group set-primary --name "$sql_group" \
  --resource-group "$central_group" --server "$central_sql"

node scripts/reconcile.mjs evidence/checkout.jsonl "https://$LAB_PUBLIC_HOST"
~~~

A separate forced failover with `--allow-data-loss` is for explicit disposable lab testing only. It can lose orders that the old primary acknowledged before replication. Report the count and earliest missing acknowledgment, and track unknown lookups separately. A successful planned switch and a simulated application outage do not measure the loss from an actual regional disaster. [Azure SQL failover policy and data loss](https://learn.microsoft.com/en-us/azure/azure-sql/database/failover-group-sql-db) · [Azure CLI failover command](https://learn.microsoft.com/en-us/cli/azure/sql/failover-group#az-sql-failover-group-set-primary)

## 5. Fail back and clean up

Before restoring the preferred region during a controlled recovery, hold its Traffic Manager endpoint disabled in the profile. Test its direct hostname and checkout out of band, verify the SQL replica is healthy, and plan the SQL failback to the original writer when appropriate. Re-enable the endpoint after validation. Priority routing can return to East US 2 once it is healthy again.

Restore the original SQL primary before further Terraform changes or teardown. When upgrading a lab created with the single-product schema, rerun the SQL bootstrap before updating the API scale sets. The migration adds catalog items and cart receipts while retaining existing inventory and orders. Roll out later Web App releases one region at a time with `scripts/deploy-storefront.sh`. Updating VMSS cloud-init changes the VM model. Roll the new model into instances in one region at a time with a planned reimage only after protecting the healthy region’s capacity.

Export the timeline and results. Record both targets and actual observations. Start with two minutes for browsing and five minutes for checkout as lab targets, then refine them with repeated trials.

Remove the public DNS record for this lab when finished, review the Terraform destroy plan, then apply it to this lab state.

~~~bash
terraform -chdir=infra plan -destroy -out=decommission.tfplan
terraform -chdir=infra apply decommission.tfplan
~~~
