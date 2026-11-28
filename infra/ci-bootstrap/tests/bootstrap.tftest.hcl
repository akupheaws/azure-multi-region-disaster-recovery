mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = { tenant_id = "22222222-2222-4222-8222-222222222222" }
  }
}

variables {
  subscription_id   = "11111111-1111-4111-8111-111111111111"
  prefix            = "northlinetest"
  github_repository = "example/Northline"
}

run "private_state_and_isolated_github_roles" {
  command = plan

  assert {
    condition     = toset(keys(azurerm_resource_group.lab)) == toset(["shared", "eastus2", "centralus"])
    error_message = "The bootstrap must provide the three workload resource group scopes."
  }

  assert {
    condition     = !azurerm_storage_account.state.shared_access_key_enabled && !azurerm_storage_account.state.allow_nested_items_to_be_public && alltrue([for container in azurerm_storage_container.private : container.container_access_type == "private"])
    error_message = "State and plan artifacts must be private and Entra-only."
  }

  assert {
    condition     = azurerm_role_assignment.workload["plan/shared"].role_definition_name == "Reader" && azurerm_role_assignment.workload["apply/shared"].role_definition_name == "Contributor" && length(azurerm_role_assignment.workload) == 6 && length(azurerm_role_assignment.storage) == 4
    error_message = "Plan and apply must use separate identities scoped to the workload groups and containers."
  }

  assert {
    condition     = azurerm_federated_identity_credential.github["plan"].subject == "repo:example/Northline:environment:azure-lab-plan" && azurerm_federated_identity_credential.github["apply"].subject == "repo:example/Northline:environment:azure-lab"
    error_message = "Each classic subject must match the corresponding GitHub environment."
  }
}

run "immutable_github_subjects" {
  command = plan

  variables {
    github_immutable_ids = { owner = "123456", repository = "654321" }
  }

  assert {
    condition     = azurerm_federated_identity_credential.github["plan"].subject == "repo:example@123456/Northline@654321:environment:azure-lab-plan" && azurerm_federated_identity_credential.github["apply"].subject == "repo:example@123456/Northline@654321:environment:azure-lab"
    error_message = "New repositories' immutable claims must include owner and repository IDs."
  }
}
