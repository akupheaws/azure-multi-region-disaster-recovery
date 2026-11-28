output "repository_variables" {
  description = "Copy these values into GitHub Actions repository variables."
  value = {
    LAB_PREFIX            = var.prefix
    AZURE_SUBSCRIPTION_ID = var.subscription_id
    AZURE_TENANT_ID       = data.azurerm_client_config.current.tenant_id
    AZURE_STATE_ACCOUNT   = azurerm_storage_account.state.name
  }
}

output "environment_client_ids" {
  description = "Each GitHub environment gets its own AZURE_CLIENT_ID variable."
  value = {
    for key, environment in local.environments : environment.name => azurerm_user_assigned_identity.github[key].client_id
  }
}

output "federated_subjects" {
  value = { for credential in azurerm_federated_identity_credential.github : credential.name => credential.subject }
}

output "workload_resource_groups" {
  value = { for key, group in azurerm_resource_group.lab : key => group.name }
}
