locals {
  group_name          = "${var.name}-rg"
  resource_group_name = var.use_bootstrapped_group ? data.azurerm_resource_group.region[0].name : azurerm_resource_group.region[0].name
  frontend_name       = "checkout"
  app_cidr            = cidrsubnet(var.address_space, 10, 0)
  api_cidr            = cidrsubnet(var.address_space, 10, 4)
  endpoints_cidr      = cidrsubnet(var.address_space, 10, 8)
  api_lb_ip           = cidrhost(local.api_cidr, 10)
  api_port            = 8080
  zones               = var.zone_redundant ? ["1", "2", "3"] : null
  workload_tags       = merge(var.tags, { region = var.location })
}

moved {
  from = azurerm_resource_group.region
  to   = azurerm_resource_group.region[0]
}

data "azurerm_resource_group" "region" {
  count = var.use_bootstrapped_group ? 1 : 0
  name  = local.group_name
}

resource "azurerm_resource_group" "region" {
  count = var.use_bootstrapped_group ? 0 : 1

  name     = local.group_name
  location = var.location
  tags     = local.workload_tags
}

resource "azurerm_virtual_network" "region" {
  name                = "${var.name}-vnet"
  location            = var.location
  resource_group_name = local.resource_group_name
  address_space       = [var.address_space]
  tags                = local.workload_tags
}

resource "azurerm_subnet" "web" {
  name                 = "webapp-integration"
  resource_group_name  = local.resource_group_name
  virtual_network_name = azurerm_virtual_network.region.name
  address_prefixes     = [local.app_cidr]

  delegation {
    name = "app-service"
    service_delegation {
      name    = "Microsoft.Web/serverFarms"
      actions = ["Microsoft.Network/virtualNetworks/subnets/action"]
    }
  }
}

resource "azurerm_subnet" "api" {
  name                            = "private-checkout"
  resource_group_name             = local.resource_group_name
  virtual_network_name            = azurerm_virtual_network.region.name
  address_prefixes                = [local.api_cidr]
  default_outbound_access_enabled = false
}

resource "azurerm_subnet" "endpoints" {
  name                              = "private-endpoints"
  resource_group_name               = local.resource_group_name
  virtual_network_name              = azurerm_virtual_network.region.name
  address_prefixes                  = [local.endpoints_cidr]
  private_endpoint_network_policies = "NetworkSecurityGroupEnabled"
}

resource "azurerm_network_security_group" "api" {
  name                = "${var.name}-api-nsg"
  resource_group_name = local.resource_group_name
  location            = var.location
  tags                = local.workload_tags

  security_rule {
    name                       = "allow-storefront-api"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = tostring(local.api_port)
    source_address_prefix      = local.app_cidr
    destination_address_prefix = local.api_cidr
  }

  security_rule {
    name                       = "allow-azure-load-balancer-probes"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = tostring(local.api_port)
    source_address_prefix      = "AzureLoadBalancer"
    destination_address_prefix = local.api_cidr
  }

  security_rule {
    name                       = "deny-other-inbound"
    priority                   = 200
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "api" {
  subnet_id                 = azurerm_subnet.api.id
  network_security_group_id = azurerm_network_security_group.api.id
}

resource "azurerm_public_ip" "bootstrap_egress" {
  name                = "${var.name}-egress-ip"
  resource_group_name = local.resource_group_name
  location            = var.location
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = local.workload_tags
}

resource "azurerm_nat_gateway" "api_egress" {
  name                = "${var.name}-nat"
  resource_group_name = local.resource_group_name
  location            = var.location
  sku_name            = "Standard"
  tags                = local.workload_tags
}

resource "azurerm_nat_gateway_public_ip_association" "api" {
  nat_gateway_id       = azurerm_nat_gateway.api_egress.id
  public_ip_address_id = azurerm_public_ip.bootstrap_egress.id
}

resource "azurerm_subnet_nat_gateway_association" "api" {
  subnet_id      = azurerm_subnet.api.id
  nat_gateway_id = azurerm_nat_gateway.api_egress.id
  depends_on     = [azurerm_nat_gateway_public_ip_association.api]
}

resource "azurerm_lb" "api" {
  name                = "${var.name}-checkout-ilb"
  resource_group_name = local.resource_group_name
  location            = var.location
  sku                 = "Standard"
  tags                = local.workload_tags

  frontend_ip_configuration {
    name                          = local.frontend_name
    subnet_id                     = azurerm_subnet.api.id
    private_ip_address            = local.api_lb_ip
    private_ip_address_allocation = "Static"
    zones                         = local.zones
  }
}

resource "azurerm_lb_backend_address_pool" "api" {
  name            = "checkout-api"
  loadbalancer_id = azurerm_lb.api.id
}

resource "azurerm_lb_probe" "api" {
  name                = "instance-health"
  loadbalancer_id     = azurerm_lb.api.id
  protocol            = "Http"
  request_path        = "/healthz"
  port                = local.api_port
  interval_in_seconds = 5
  number_of_probes    = 2
}

resource "azurerm_lb_rule" "api" {
  name                           = "checkout-tcp"
  loadbalancer_id                = azurerm_lb.api.id
  frontend_ip_configuration_name = local.frontend_name
  protocol                       = "Tcp"
  frontend_port                  = local.api_port
  backend_port                   = local.api_port
  backend_address_pool_ids       = [azurerm_lb_backend_address_pool.api.id]
  probe_id                       = azurerm_lb_probe.api.id
}

resource "azurerm_network_security_group" "web_integration" {
  name                = "${var.name}-web-integration-nsg"
  resource_group_name = local.resource_group_name
  location            = var.location
  tags                = local.workload_tags

  security_rule {
    name                       = "deny-inbound"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "web_integration" {
  subnet_id                 = azurerm_subnet.web.id
  network_security_group_id = azurerm_network_security_group.web_integration.id
}

resource "azurerm_network_security_group" "sql_endpoints" {
  name                = "${var.name}-sql-endpoints-nsg"
  resource_group_name = local.resource_group_name
  location            = var.location
  tags                = local.workload_tags

  security_rule {
    name                       = "allow-api-to-sql"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "1433"
    source_address_prefixes    = var.sql_source_cidrs
    destination_address_prefix = local.endpoints_cidr
  }

  security_rule {
    name                       = "deny-other-inbound"
    priority                   = 200
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "sql_endpoints" {
  subnet_id                 = azurerm_subnet.endpoints.id
  network_security_group_id = azurerm_network_security_group.sql_endpoints.id
}
