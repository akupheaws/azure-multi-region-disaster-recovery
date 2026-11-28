output "traffic_manager" {
  value = {
    profile        = azurerm_traffic_manager_profile.storefront.name
    fqdn           = azurerm_traffic_manager_profile.storefront.fqdn
    resource_group = local.shared_resource_group
  }
}

output "regions" {
  value = {
    for key, region in module.region : key => {
      resource_group      = region.resource_group
      web_app             = region.web_app_name
      hostname            = region.web_hostname
      vmss                = region.api_vmss_name
      checkout_private_ip = region.api_load_balancer_ip
      sql_server          = azurerm_mssql_server.checkout[key].name
    }
  }
}

output "database" {
  value = {
    failover_group  = azurerm_mssql_failover_group.checkout.name
    listener        = local.sql_listener
    database        = local.database_name
    original_region = local.primary
  }
}

output "bootstrap" {
  value = var.bootstrap_sql ? {
    vm             = azurerm_linux_virtual_machine.sql_bootstrap[0].name
    resource_group = module.region[local.primary].resource_group
  } : null
}

output "domain_verification" {
  sensitive = true
  value     = { for key, region in module.region : key => region.domain_verification_id }
}

output "load_testing" {
  value = {
    name           = azurerm_load_test.checkout.name
    resource_group = local.shared_resource_group
  }
}
