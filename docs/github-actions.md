# Provision Northline from GitHub Actions

Use this sequence for a new lab in the Azure subscription you intend to bill. Keep the **bootstrap stack** and the **storefront workload stack** separate. The bootstrap stack owns the GitHub identities, Azure Blob storage, and the three resource group scopes. The workload owns what runs inside those groups.

## 1. Prepare the repository and Azure subscription

Publish the project to `akupheaws/azure-multi-region-disaster-recovery` and protect its `main` branch. The Azure workflows run from that branch. Pick a globally unique project prefix. For the full DNS failover drill, also prepare a public HTTPS subdomain and a certificate that covers it.

In the Azure lab subscription, confirm the workload SKUs and VM quotas in East US 2 and Central US. The defaults include Premium App Service workers, VM Scale Sets, NAT gateways, and two provisioned SQL databases. Verify that Encryption at Host is registered in the subscription. The operator running the bootstrap needs permission to create resources, register the required Azure providers, and assign the scoped roles.

The checkout scale sets and SQL initialization VM default to `Standard_D2s_v6`, with two vCPUs each. With `bootstrap_sql` enabled, the first provision needs six available vCPUs in East US 2 and four in Central US. After SQL initialization and VM removal, the checkout tier can use up to eight vCPUs per region. Check both the selected family quota and the total regional quota in each region. [Dsv6 VM sizes](https://learn.microsoft.com/en-us/azure/virtual-machines/sizes/general-purpose/dsv6-series) · [Azure VM quotas](https://learn.microsoft.com/en-us/azure/virtual-machines/quotas)

To use a regional Dsv5 quota, set the repository variable `LAB_VM_SIZES` to `{"eastus2":"Standard_D2s_v5"}` for East US 2. Each override affects the specified region. The temporary SQL VM uses the East US 2 size. With that VM present, a `Standard_D2s_v5` checkout scale set can grow to three instances in East US 2, keeping the total at eight vCPUs. The maximum returns to four after the initialization VM is removed. For a terminal deployment, use `vm_size_overrides = { eastus2 = "Standard_D2s_v5" }` in your Terraform variables file. [Dsv5 VM sizes](https://learn.microsoft.com/en-us/azure/virtual-machines/sizes/general-purpose/dsv5-series)

Dsv6 compute uses Accelerated Networking and distinct Azure resource names. Review the replacement actions in the provision plan when switching a region between Dsv5 and Dsv6 so that Azure can create the scale set with the correct storage controller. [Azure v6 migration guidance](https://learn.microsoft.com/en-us/azure/virtual-machines/sizes/lifecycle/sizes-v6-v7-modernization-plan)

The storefront uses two zone-redundant Linux P1v3 workers per region and can scale to four. If Azure reports zero effective quota during plan creation while My quotas shows available workers, give Azure Support the exact SKU, region, and deployment error. [App Service zone redundancy](https://learn.microsoft.com/en-us/azure/app-service/configure-zone-redundancy) · [App Service quota troubleshooting](https://learn.microsoft.com/en-us/troubleshoot/azure/app-service/troubleshoot-non-zone-redundant-quota-requests)

The CLI checks below are optional. You can also verify the subscription and feature in the Azure portal.

~~~bash
az login
az account set --subscription '<lab-subscription>'
az feature show --namespace Microsoft.Compute --name EncryptionAtHost --query properties.state -o tsv

repo='akupheaws/azure-multi-region-disaster-recovery'
gh api "repos/$repo" --jq '{repository: .full_name, owner_id: .owner.id, repository_id: .id}'
~~~

This repository was created after July 15, 2026 and uses GitHub’s immutable default OIDC subject format. The workflow reads the owner and repository IDs from GitHub. For a terminal bootstrap, the example includes those IDs. When reusing the terminal path in another repository, enter that repository’s name and IDs. For an older repository using classic subjects, omit `github_immutable_ids` in your terminal bootstrap inputs. [GitHub OIDC subject formats](https://docs.github.com/en/actions/reference/security/oidc#immutable-subject-claims)

## 2. Bootstrap Azure identity and state

### From GitHub Actions

1. In GitHub Settings, create the `azure-lab-bootstrap` environment. Restrict it to `main` and set a required reviewer. Create a dedicated Azure managed identity or Entra application for this environment, then add a federated credential with issuer `https://token.actions.githubusercontent.com`, audience `api://AzureADTokenExchange`, and the subject below. [GitHub environments](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments) · [Azure OIDC federation](https://learn.microsoft.com/en-us/azure/developer/github/connect-from-azure-openid-connect)

   ~~~text
   repo:akupheaws@198285965/azure-multi-region-disaster-recovery@1475764287:environment:azure-lab-bootstrap
   ~~~

2. In the lab subscription, grant the bootstrap identity Contributor and Role Based Access Control Administrator. Limit its role assignments to Reader, Contributor, and Storage Blob Data Contributor for service principals. The bootstrap uses these roles for the plan and apply identities it creates. [Azure role delegation](https://learn.microsoft.com/en-us/azure/role-based-access-control/delegate-role-assignments-portal)
3. Use an existing Azure storage account with a private `bootstrap-state` container and grant the bootstrap identity Storage Blob Data Contributor on that container. The Blob endpoint must be reachable by the GitHub-hosted runner. The workflow stores bootstrap state at `github/1475764287/ci-bootstrap.tfstate`. Use a storage account separate from the `<prefix>state` workload account created by Terraform. For an existing terminal bootstrap, migrate its state to this backend and key before running the workflow. [Terraform Azure Blob backend](https://developer.hashicorp.com/terraform/language/backend/azurerm) · [Terraform backend migration](https://developer.hashicorp.com/terraform/language/backend#changing-configuration)
4. In the `azure-lab-bootstrap` environment variables, set `AZURE_BOOTSTRAP_CLIENT_ID` to the bootstrap identity's client ID and `AZURE_BOOTSTRAP_STATE_ACCOUNT` to the existing state account name. Set `AZURE_SUBSCRIPTION_ID` as a repository variable. Set `AZURE_TENANT_ID` if your tenant differs from the default in the workflow.
5. Open **Actions → Bootstrap Azure CI**, run it from `main`, and enter your lab prefix. Review the plan from the first run, then dispatch again with the same prefix and **Apply the bootstrap plan after generating it** selected. This dispatch generates and applies a fresh plan. Copy the repository variables and the `azure-lab-plan` client ID from the successful run summary, then continue to step 3.

### From your terminal

~~~bash
cp infra/ci-bootstrap/terraform.tfvars.example infra/ci-bootstrap/terraform.tfvars
# Edit terraform.tfvars with the lab subscription and unique prefix.
terraform -chdir=infra/ci-bootstrap init
terraform -chdir=infra/ci-bootstrap plan -out=bootstrap.tfplan
terraform -chdir=infra/ci-bootstrap apply bootstrap.tfplan

terraform -chdir=infra/ci-bootstrap output -json repository_variables
terraform -chdir=infra/ci-bootstrap output -json environment_client_ids
~~~

Securely back up the local bootstrap state when you use the terminal path. Both paths create the `tfstate` container for workload state and the `tfplans` container for saved plans. Saved plans expire after three days. Both containers use Entra authorization and Azure Blob encryption. GitHub-hosted runners reach the storage endpoint over HTTPS. The bootstrap disables anonymous access and storage account keys and sends blob read, write, and delete events to its own Log Analytics workspace. [Terraform Azure Blob backend](https://developer.hashicorp.com/terraform/language/backend/azurerm) · [Azure Blob Storage monitoring](https://learn.microsoft.com/en-us/azure/storage/blobs/monitor-blob-storage-reference)

Start this pipeline with a fresh prefix and workload state. An existing standalone deployment needs an explicit state and resource group ownership migration before switching modes.

## 3. Configure GitHub environments

Under **Settings → Environments**, create `azure-lab-plan` and `azure-lab`. Set both deployment branch rules to `main`. Set a required reviewer on `azure-lab` so a change or drill waits for approval. Required reviewer availability depends on your GitHub plan and repository visibility. Verify the review gate before starting a run that makes Azure changes. [GitHub deployment environments](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments)

| Name | Where to set it | Value |
|---|---|---|
| `LAB_PREFIX`, `AZURE_SUBSCRIPTION_ID`, `AZURE_STATE_ACCOUNT` | Repository variables | Copy from the `repository_variables` output. |
| `AZURE_TENANT_ID` | Repository variable | Overrides the default directory of `GitHub-Actions-OIDC`. For bootstrap-managed identities, copy it from `repository_variables`. |
| `AZURE_CLIENT_ID` | Variable in each environment | In `azure-lab-plan`, set the Reader identity from `environment_client_ids`. In `azure-lab`, it overrides the default `GitHub-Actions-OIDC` application. To use the bootstrap-managed apply identity, copy its client ID here. |
| `LAB_SSH_PUBLIC_KEY` | Repository variable | A valid RSA SSH **public** key for private VM provisioning. |
| `LAB_WRITE_KEY_SHA256` | Repository variable | SHA-256 hash of the test checkout code. |
| `LAB_WRITE_KEY` | `azure-lab` environment secret | The random test checkout code used by the deployment smoke test and game-day observer. |
| `LAB_VM_SIZES` | Repository variable, optional | JSON map of regional VM sizes. For example, `{"eastus2":"Standard_D2s_v5"}`. Omitted regions use the Terraform default. |
| `LAB_PUBLIC_HOST` | Repository variable | Shared hostname for the game-day workflow, without a scheme or path. |

### Use the existing Entra app registration

The `azure-lab` jobs default to the `GitHub-Actions-OIDC` application. If this environment already has an `AZURE_CLIENT_ID` variable, update it to the registration's Application (client) ID to select the app. Set `AZURE_SUBSCRIPTION_ID` to the lab subscription from the Azure portal or bootstrap output.

The registration needs a federated identity credential for the `azure-lab` environment. In Microsoft Entra, use issuer `https://token.actions.githubusercontent.com`, audience `api://AzureADTokenExchange`, and the following subject. [Azure Login with OIDC](https://learn.microsoft.com/en-us/azure/developer/github/connect-from-azure-openid-connect) · [GitHub OIDC subject formats](https://docs.github.com/en/actions/reference/security/oidc#example-subject-claims)

~~~text
repo:akupheaws@198285965/azure-multi-region-disaster-recovery@1475764287:environment:azure-lab
~~~

Grant the application's service principal Contributor on the three lab resource groups and Storage Blob Data Contributor on the `tfstate` and `tfplans` containers. The `azure-lab-plan` jobs use the separate bootstrap identity.

For example, create a random checkout code locally. Set the secret through GitHub CLI or the UI and record its hash as a variable. The SSH private key stays on your workstation.

~~~bash
export LAB_WRITE_KEY="$(openssl rand -hex 24)"
lab_checkout_hash="$(printf '%s' "$LAB_WRITE_KEY" | openssl dgst -sha256 | awk '{print $NF}')"
gh secret set LAB_WRITE_KEY --env azure-lab --repo "$repo" <<< "$LAB_WRITE_KEY"
gh variable set LAB_WRITE_KEY_SHA256 --repo "$repo" --body "$lab_checkout_hash"
~~~

## 4. Run the first deployment

1. Run **Validate** from a pull request or push to `main`. It lints workflows, validates both Terraform stacks with mocked plans, and tests checkout and the plan handoff.
2. Run **Provision Azure lab** from `main` and turn on `bootstrap_sql` for this first deployment. Review the plan job summary and approve the apply job. The summary lists action types and resource addresses. The apply job downloads the saved plan from Azure and verifies its digest before applying it.
3. Run **Deploy storefront and checkout**. The workflow confirms SQL initialization through the private bootstrap VM, deploys and verifies a test order in Central US, then repeats that in East US 2. For later API releases, apply the updated VM model first, then select `rollout_checkout_api` to update and reimage pending instances one at a time.
4. Run **Provision Azure lab** again with `bootstrap_sql` off to remove the temporary SQL initialization VM. Review the plan before applying.
5. Complete [the shared hostname and TLS steps](azure-runbook.md#2-use-one-real-https-hostname-for-the-region-switch) for both regional apps. Verify a test order at that hostname and set `LAB_PUBLIC_HOST`.

Terraform state locking and a shared workflow concurrency group serialize the Azure workflows. Keep the workload state separate from your local standalone deployment. If Azure rejects an old saved plan after a failed or partial apply, dispatch a new plan before applying again. [GitHub Actions concurrency](https://docs.github.com/en/actions/concepts/workflows-and-actions/concurrency) · [Azure VMSS reimage](https://learn.microsoft.com/en-us/azure/virtual-machine-scale-sets/virtual-machine-scale-sets-reimage-virtual-machine)

## 5. Test recovery and decommission

1. Start with a healthy East US 2 baseline and a ready Central US standby. For peak-load evidence, import the provided Locust test into the Azure Load Testing resource shown by the `load_testing` Terraform output and run the load separately. The game-day observer records individual orders and DNS answers during the selected drill.
2. Run **Azure failover game day** and pick one scenario. For a single VM failure it verifies orders on another API VM. For a regional checkout failure it verifies orders through Central US. For planned SQL promotion it verifies checkout after the writer moves. The workflow reconciles order receipts and publishes the synthetic evidence artifact. It also attempts to restore the baseline when the run finishes. API fault markers have an automatic expiry, and interrupted SQL changes can be recovered with the manual failback runbook.
3. Confirm East US 2 is the original SQL writer again. Run **Decommission Azure lab**, select the confirmation checkbox, review the destroy plan, and approve its apply. This removes the workload resources in the shared and regional groups. The bootstrap storage, audit workspace, identities, and empty group scopes stay in place for another run. Remove the lab’s external CNAME when retiring the hostname.

An Azure plan, successful credentials exchange, and measured recovery require a real repository and deployment. Local tests validate the workflow syntax, Terraform contracts, and the plan checksum handoff without starting resources.
