resource "azurerm_user_assigned_identity" "sql_bootstrap" {
  name                = "${var.prefix}-sql-init"
  resource_group_name = local.shared_resource_group
  location            = local.primary
  tags                = local.tags
}

resource "azurerm_mssql_server" "checkout" {
  #checkov:skip=CKV2_AZURE_45:Both for_each servers have matching private endpoints and public network access disabled. The Terraform contract verifies both relationships.
  #checkov:skip=CKV2_AZURE_2:Defender for SQL vulnerability assessment is a separate tenant policy and subscription cost.
  #checkov:skip=CKV_AZURE_23:AzureRM v4 configures server auditing with the separate server audit policy in monitoring.tf.
  #checkov:skip=CKV_AZURE_24:Audit logs are retained in a Log Analytics workspace for 90 days.
  for_each = local.regions

  name                          = "${var.prefix}-${each.key}-sql"
  resource_group_name           = module.region[each.key].resource_group
  location                      = each.key
  version                       = "12.0"
  minimum_tls_version           = "1.2"
  connection_policy             = "Proxy"
  public_network_access_enabled = false
  tags                          = local.tags

  azuread_administrator {
    login_username              = azurerm_user_assigned_identity.sql_bootstrap.name
    object_id                   = azurerm_user_assigned_identity.sql_bootstrap.principal_id
    tenant_id                   = data.azurerm_client_config.current.tenant_id
    azuread_authentication_only = true
  }
}

resource "azurerm_mssql_database" "writer" {
  #checkov:skip=CKV_AZURE_224:Synthetic checkout uses conventional SQL transactions. Cryptographic ledger is outside the workload requirements.
  name                                = local.database_name
  server_id                           = azurerm_mssql_server.checkout[local.primary].id
  sku_name                            = var.sql_sku
  max_size_gb                         = 16
  zone_redundant                      = var.zone_redundant
  storage_account_type                = "Geo"
  transparent_data_encryption_enabled = true
  tags                                = local.tags
}

resource "azurerm_mssql_database" "replica" {
  #checkov:skip=CKV_AZURE_224:The geo-replica must match the synthetic checkout database configuration.
  name                        = local.database_name
  server_id                   = azurerm_mssql_server.checkout[local.secondary].id
  create_mode                 = "Secondary"
  creation_source_database_id = azurerm_mssql_database.writer.id
  sku_name                    = var.sql_sku
  zone_redundant              = var.zone_redundant
  tags                        = local.tags
}

resource "azurerm_mssql_failover_group" "checkout" {
  name                                      = local.sql_group
  server_id                                 = azurerm_mssql_server.checkout[local.primary].id
  databases                                 = [azurerm_mssql_database.writer.id]
  readonly_endpoint_failover_policy_enabled = false
  tags                                      = local.tags

  partner_server {
    id = azurerm_mssql_server.checkout[local.secondary].id
  }

  read_write_endpoint_failover_policy {
    mode = "Manual"
  }

  depends_on = [azurerm_mssql_database.replica]
}

resource "azurerm_private_dns_zone" "sql" {
  name                = "privatelink.database.windows.net"
  resource_group_name = local.shared_resource_group
  tags                = local.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "sql" {
  for_each = local.regions

  name                  = each.key
  resource_group_name   = local.shared_resource_group
  private_dns_zone_name = azurerm_private_dns_zone.sql.name
  virtual_network_id    = module.region[each.key].virtual_network_id
  registration_enabled  = false
  tags                  = local.tags
}

resource "azurerm_private_endpoint" "sql" {
  for_each = local.regions

  name                = "${var.prefix}-${each.key}-sql-pe"
  location            = each.key
  resource_group_name = module.region[each.key].resource_group
  subnet_id           = module.region[each.key].endpoint_subnet_id
  tags                = local.tags

  private_service_connection {
    name                           = "sql"
    private_connection_resource_id = azurerm_mssql_server.checkout[each.key].id
    subresource_names              = ["sqlServer"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "default"
    private_dns_zone_ids = [azurerm_private_dns_zone.sql.id]
  }
}
