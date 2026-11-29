locals {
  regions = {
    eastus2   = { priority = 1, cidr = "10.41.0.0/16" }
    centralus = { priority = 2, cidr = "10.42.0.0/16" }
  }
  primary       = "eastus2"
  secondary     = "centralus"
  database_name = "checkout"
  sql_group     = "${var.prefix}-checkout"
  sql_listener  = "${local.sql_group}.database.windows.net"
  tags          = { workload = "black-friday-checkout-lab", environment = "lab", managed_by = "terraform" }
  api_dir       = "${path.module}/../app/checkout-api"
  init_script   = "${path.module}/cloud-init/install-node.sh"

  use_dsv6      = can(regex("(?i)^Standard_D[0-9]+s_v6$", var.vm_size))
  sql_init_name = "${var.prefix}-sql-init${local.use_dsv6 ? "-dsv6" : ""}"
}

data "azurerm_client_config" "current" {}

locals {
  shared_name           = "${var.prefix}-shared-rg"
  shared_resource_group = var.use_bootstrapped_groups ? data.azurerm_resource_group.shared[0].name : azurerm_resource_group.shared[0].name
}

moved {
  from = azurerm_resource_group.shared
  to   = azurerm_resource_group.shared[0]
}

data "azurerm_resource_group" "shared" {
  count = var.use_bootstrapped_groups ? 1 : 0
  name  = local.shared_name
}

resource "azurerm_resource_group" "shared" {
  count = var.use_bootstrapped_groups ? 0 : 1

  name     = local.shared_name
  location = local.primary
  tags     = local.tags
}

module "region" {
  source   = "./modules/region"
  for_each = local.regions

  name                   = "${var.prefix}-${each.key}"
  location               = each.key
  use_bootstrapped_group = var.use_bootstrapped_groups
  address_space          = each.value.cidr
  sql_source_cidrs       = [for region in local.regions : cidrsubnet(region.cidr, 10, 4)]
  ssh_public_key         = var.ssh_public_key
  write_access_sha256    = trimspace(var.write_access_sha256)
  sql_host               = local.sql_listener
  sql_database           = local.database_name
  vm_size                = var.vm_size
  use_dsv6               = local.use_dsv6
  zone_redundant         = var.zone_redundant
  web_max_workers        = var.web_max_workers
  tags                   = local.tags
  api_dir                = abspath(local.api_dir)
  install_script         = abspath(local.init_script)
}

resource "azurerm_virtual_network_peering" "east_to_central" {
  name                         = "sql-to-centralus"
  resource_group_name          = module.region[local.primary].resource_group
  virtual_network_name         = module.region[local.primary].virtual_network_name
  remote_virtual_network_id    = module.region[local.secondary].virtual_network_id
  allow_virtual_network_access = true
}

resource "azurerm_virtual_network_peering" "central_to_east" {
  name                         = "sql-to-eastus2"
  resource_group_name          = module.region[local.secondary].resource_group
  virtual_network_name         = module.region[local.secondary].virtual_network_name
  remote_virtual_network_id    = module.region[local.primary].virtual_network_id
  allow_virtual_network_access = true

  # The two reciprocal peerings are serialized for Azure's network API.
  depends_on = [azurerm_virtual_network_peering.east_to_central]
}

resource "azurerm_traffic_manager_profile" "storefront" {
  name                   = "${var.prefix}-storefront"
  resource_group_name    = local.shared_resource_group
  traffic_routing_method = "Priority"
  traffic_view_enabled   = false
  tags                   = local.tags

  dns_config {
    relative_name = "${var.prefix}-storefront"
    ttl           = 30
  }

  monitor_config {
    protocol                     = "HTTPS"
    port                         = 443
    path                         = "/traffic-ready"
    interval_in_seconds          = 10
    timeout_in_seconds           = 5
    tolerated_number_of_failures = 2
  }
}

resource "azurerm_traffic_manager_azure_endpoint" "storefront" {
  for_each = local.regions

  name               = each.key
  profile_id         = azurerm_traffic_manager_profile.storefront.id
  target_resource_id = module.region[each.key].web_app_id
  priority           = each.value.priority
}
