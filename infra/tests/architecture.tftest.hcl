mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = { tenant_id = "22222222-2222-4222-8222-222222222222" }
  }
}

variables {
  subscription_id     = "11111111-1111-4111-8111-111111111111"
  prefix              = "northlinetest"
  ssh_public_key      = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQD5RMB9jF23lrAL3W/iimCM1XIA5Z5gF76E3U3ZX4pj07U0pwkLCUmgMugwsCELrXdhhCtzYv3vgae17aPwZDrvstqE1QPRYM4o1H+m14XfncMtH0tEJI3F6EQBFhTzj1yUjR5o3QkO25/XahLu55HAUFLiBwd/kzW4G2um9OzcmaeH3AQBM+Ev+pR2BlcB4yL+4rRw0XI7TQCdEF3QefmTHuPswL9JCiPGGUg8BPg0WeawzvWNgPlHxSCyrjN6B/SsYvE4tG4MJEXmfsomCwLNjMVdEYBP2ZJPatsGsmNrhQ11lOnmpL+AhIL3pJeCN0rAl4F73fRXx0QlS+vDEP8e0JE1175LQNajVCezBcqnhTifyt1Fld/9pSJbvqfZ06ppj8O2UYD92YKPYwLYOSKr3nSNbz+F9hIOxW5H865whx0I3Kw21u7rh2E1yDy7rYNxDeLBPvpFsoijksz2ffPpr10zyT56aXLPxxKfqGJ4FK8AFeNYh9WTZ0MRxZjZuZk= terraform-mock-fixture"
  write_access_sha256 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\r\n"
}

run "two_private_database_paths_and_priority_failover" {
  command = plan

  override_resource {
    target          = azurerm_mssql_server.checkout["eastus2"]
    override_during = plan
    values = {
      id = "/subscriptions/11111111-1111-4111-8111-111111111111/resourceGroups/northlinetest-eastus2-rg/providers/Microsoft.Sql/servers/northlinetest-eastus2-sql"
    }
  }
  override_resource {
    target          = azurerm_mssql_server.checkout["centralus"]
    override_during = plan
    values = {
      id = "/subscriptions/11111111-1111-4111-8111-111111111111/resourceGroups/northlinetest-centralus-rg/providers/Microsoft.Sql/servers/northlinetest-centralus-sql"
    }
  }

  assert {
    condition     = azurerm_traffic_manager_profile.storefront.traffic_routing_method == "Priority" && azurerm_traffic_manager_azure_endpoint.storefront["eastus2"].priority == 1 && azurerm_traffic_manager_azure_endpoint.storefront["centralus"].priority == 2
    error_message = "Traffic Manager must prioritize East US 2 and keep Central US as standby."
  }

  assert {
    condition = alltrue([
      for region, server in azurerm_mssql_server.checkout :
      !server.public_network_access_enabled &&
      server.minimum_tls_version == "1.2" &&
      server.azuread_administrator[0].azuread_authentication_only &&
      one(azurerm_private_endpoint.sql[region].private_service_connection).private_connection_resource_id == server.id
    ]) && length(azurerm_private_dns_zone_virtual_network_link.sql) == 2
    error_message = "Both SQL servers must have matching private endpoints, scoped DNS links, and Entra-only authentication."
  }

  assert {
    condition     = azurerm_mssql_database.replica.create_mode == "Secondary" && azurerm_mssql_failover_group.checkout.read_write_endpoint_failover_policy[0].mode == "Manual" && azurerm_mssql_database.writer.zone_redundant && azurerm_mssql_database.replica.zone_redundant
    error_message = "Both replicas must be zone redundant and promotion must remain customer managed."
  }

  assert {
    condition     = module.region["eastus2"].api_load_balancer_ip != module.region["centralus"].api_load_balancer_ip && length(azurerm_linux_virtual_machine.sql_bootstrap) == 0
    error_message = "Each region must use its own private load balancer, and the SQL admin VM must default to disabled."
  }

  assert {
    condition = alltrue([
      for location, region in module.region : region.api_vmss_name == "northlinetest-${location}-api-dsv6"
    ])
    error_message = "The default VM family must use a fresh Dsv6 scale set name in both regions."
  }
}

run "bootstrap_is_private_and_optional" {
  command = plan

  variables {
    bootstrap_sql = true
  }

  assert {
    condition     = length(azurerm_linux_virtual_machine.sql_bootstrap) == 1 && azurerm_linux_virtual_machine.sql_bootstrap[0].disable_password_authentication && one(azurerm_network_interface.sql_bootstrap[0].ip_configuration).public_ip_address_id == null
    error_message = "The optional bootstrap VM must use the private NIC and key-based provisioning."
  }

  assert {
    condition = (
      azurerm_linux_virtual_machine.sql_bootstrap[0].size == "Standard_D2s_v6" &&
      azurerm_linux_virtual_machine.sql_bootstrap[0].disk_controller_type == "NVMe" &&
      azurerm_network_interface.sql_bootstrap[0].accelerated_networking_enabled
    )
    error_message = "The Dsv6 bootstrap VM must use NVMe and Accelerated Networking."
  }
}

run "ci_uses_bootstrap_resource_group_scopes" {
  command = plan

  variables {
    use_bootstrapped_groups = true
  }

  assert {
    condition     = length(azurerm_resource_group.shared) == 0 && output.traffic_manager.resource_group == "northlinetest-shared-rg" && output.regions["eastus2"].resource_group == "northlinetest-eastus2-rg" && output.regions["centralus"].resource_group == "northlinetest-centralus-rg"
    error_message = "Workload state must use the resource group scopes originally granted by ci-bootstrap."
  }
}

run "east_us_2_can_use_dsv5" {
  command = plan

  variables {
    bootstrap_sql     = true
    vm_size_overrides = { eastus2 = "Standard_D2s_v5" }
  }

  assert {
    condition = (
      module.region["eastus2"].api_vmss_name == "northlinetest-eastus2-api" &&
      module.region["centralus"].api_vmss_name == "northlinetest-centralus-api-dsv6" &&
      azurerm_linux_virtual_machine.sql_bootstrap[0].size == "Standard_D2s_v5" &&
      !azurerm_network_interface.sql_bootstrap[0].accelerated_networking_enabled
    )
    error_message = "The regional override must select Dsv5 in East US 2, including the initialization VM."
  }
}
