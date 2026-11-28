locals {
  location = "eastus2"
  lab_groups = {
    shared    = "eastus2"
    eastus2   = "eastus2"
    centralus = "centralus"
  }
  environments = {
    plan  = { name = "azure-lab-plan", role = "Reader" }
    apply = { name = "azure-lab", role = "Contributor" }
  }
  repo_parts         = split("/", var.github_repository)
  subject_repository = var.github_immutable_ids == null ? var.github_repository : "${local.repo_parts[0]}@${var.github_immutable_ids.owner}/${local.repo_parts[1]}@${var.github_immutable_ids.repository}"
  tags               = { workload = "black-friday-checkout-lab", managed_by = "terraform", environment = "lab" }
  control_tags       = merge(local.tags, { purpose = "ci-bootstrap" })

  workload_grants = merge([
    for identity, environment in local.environments : {
      for group in keys(local.lab_groups) : "${identity}/${group}" => {
        identity = identity
        group    = group
        role     = environment.role
      }
    }
  ]...)
  storage_grants = merge([
    for identity in keys(local.environments) : {
      for container in ["tfstate", "tfplans"] : "${identity}/${container}" => {
        identity  = identity
        container = container
      }
    }
  ]...)
}

data "azurerm_client_config" "current" {}

resource "azurerm_resource_group" "ci" {
  name     = "${var.prefix}-ci-rg"
  location = local.location
  tags     = local.control_tags
}

resource "azurerm_resource_group" "lab" {
  for_each = local.lab_groups

  name     = "${var.prefix}-${each.key}-rg"
  location = each.value
  tags     = local.tags
}

resource "azurerm_storage_account" "state" {
  #checkov:skip=CKV_AZURE_59:GitHub-hosted runners reach the endpoint over HTTPS. Both containers require Entra authorization.
  #checkov:skip=CKV_AZURE_109:Container-scoped Entra RBAC is used with GitHub-hosted runners.
  #checkov:skip=CKV2_AZURE_33:GitHub-hosted runners access the Entra-only blob endpoint over HTTPS.
  #checkov:skip=CKV2_AZURE_40:GitHub-hosted runners require public endpoint reachability. Anonymous blob access and account key authentication are disabled.
  #checkov:skip=CKV2_AZURE_1:Platform-managed encryption is used for this sandbox state account.
  #checkov:skip=CKV_AZURE_33:The state backend uses only the Blob service. The Queue service is unused.

  name                              = "${var.prefix}state"
  resource_group_name               = azurerm_resource_group.ci.name
  location                          = azurerm_resource_group.ci.location
  account_tier                      = "Standard"
  account_replication_type          = "GZRS"
  account_kind                      = "StorageV2"
  min_tls_version                   = "TLS1_2"
  https_traffic_only_enabled        = true
  allow_nested_items_to_be_public   = false
  shared_access_key_enabled         = false
  default_to_oauth_authentication   = true
  infrastructure_encryption_enabled = true
  cross_tenant_replication_enabled  = false
  local_user_enabled                = false
  tags                              = local.control_tags

  blob_properties {
    versioning_enabled = true

    delete_retention_policy {
      days = 14
    }

    container_delete_retention_policy {
      days = 14
    }
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "azurerm_storage_container" "private" {
  #checkov:skip=CKV2_AZURE_21:Blob service diagnostic settings capture StorageRead in Azure Monitor.
  for_each = toset(["tfstate", "tfplans"])

  name                  = each.key
  storage_account_id    = azurerm_storage_account.state.id
  container_access_type = "private"

  lifecycle {
    prevent_destroy = true
  }
}

resource "azurerm_log_analytics_workspace" "state_audit" {
  name                         = "${var.prefix}-state-audit"
  resource_group_name          = azurerm_resource_group.ci.name
  location                     = azurerm_resource_group.ci.location
  sku                          = "PerGB2018"
  retention_in_days            = 90
  daily_quota_gb               = 1
  local_authentication_enabled = false
  tags                         = local.control_tags
}

resource "azurerm_monitor_diagnostic_setting" "state_audit" {
  name                           = "terraform-blob-access"
  target_resource_id             = "${azurerm_storage_account.state.id}/blobServices/default"
  log_analytics_workspace_id     = azurerm_log_analytics_workspace.state_audit.id
  log_analytics_destination_type = "Dedicated"

  enabled_log {
    category = "StorageRead"
  }

  enabled_log {
    category = "StorageWrite"
  }

  enabled_log {
    category = "StorageDelete"
  }
}

resource "azurerm_storage_management_policy" "plans" {
  storage_account_id = azurerm_storage_account.state.id

  rule {
    name    = "expire-saved-plans"
    enabled = true

    filters {
      prefix_match = ["tfplans/"]
      blob_types   = ["blockBlob"]
    }

    actions {
      base_blob {
        delete_after_days_since_creation_greater_than = 3
      }
      version {
        delete_after_days_since_creation = 3
      }
    }
  }
}

resource "azurerm_user_assigned_identity" "github" {
  for_each = local.environments

  name                = "${var.prefix}-github-${each.key}"
  resource_group_name = azurerm_resource_group.ci.name
  location            = azurerm_resource_group.ci.location
  tags                = local.control_tags
}

resource "azurerm_federated_identity_credential" "github" {
  for_each = local.environments

  name                      = each.value.name
  user_assigned_identity_id = azurerm_user_assigned_identity.github[each.key].id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = "https://token.actions.githubusercontent.com"
  subject                   = "repo:${local.subject_repository}:environment:${each.value.name}"
}

resource "azurerm_role_assignment" "workload" {
  for_each = local.workload_grants

  scope                            = azurerm_resource_group.lab[each.value.group].id
  role_definition_name             = each.value.role
  principal_id                     = azurerm_user_assigned_identity.github[each.value.identity].principal_id
  principal_type                   = "ServicePrincipal"
  skip_service_principal_aad_check = true
}

resource "azurerm_role_assignment" "storage" {
  for_each = local.storage_grants

  scope                            = azurerm_storage_container.private[each.value.container].id
  role_definition_name             = "Storage Blob Data Contributor"
  principal_id                     = azurerm_user_assigned_identity.github[each.value.identity].principal_id
  principal_type                   = "ServicePrincipal"
  skip_service_principal_aad_check = true
}
