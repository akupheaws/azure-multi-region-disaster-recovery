resource "azurerm_log_analytics_workspace" "audit" {
  name                         = "${var.prefix}-checkout-audit"
  resource_group_name          = local.shared_resource_group
  location                     = local.primary
  sku                          = "PerGB2018"
  retention_in_days            = 90
  daily_quota_gb               = 1
  local_authentication_enabled = false
  tags                         = local.tags
}

resource "azurerm_monitor_diagnostic_setting" "sql_audit" {
  for_each = azurerm_mssql_server.checkout

  name                       = "checkout-sql-audit"
  target_resource_id         = "${each.value.id}/databases/master"
  log_analytics_workspace_id = azurerm_log_analytics_workspace.audit.id

  enabled_log {
    category = "SQLSecurityAuditEvents"
  }
}

resource "azurerm_mssql_server_extended_auditing_policy" "sql" {
  for_each = azurerm_mssql_server.checkout

  server_id              = each.value.id
  enabled                = true
  log_monitoring_enabled = true
  depends_on             = [azurerm_monitor_diagnostic_setting.sql_audit]
}

resource "azurerm_load_test" "checkout" {
  name                = "${var.prefix}-loadtest"
  resource_group_name = local.shared_resource_group
  location            = local.primary
  description         = "Run the Northline synthetic checkout load test."
  tags                = local.tags
}
