output "resource_group" { value = local.resource_group_name }
output "virtual_network_id" { value = azurerm_virtual_network.region.id }
output "virtual_network_name" { value = azurerm_virtual_network.region.name }
output "endpoint_subnet_id" { value = azurerm_subnet.endpoints.id }
output "api_subnet_id" {
  value = azurerm_subnet.api.id
  depends_on = [
    azurerm_subnet_nat_gateway_association.api,
    azurerm_subnet_network_security_group_association.api
  ]
}
output "api_vmss_name" { value = azurerm_linux_virtual_machine_scale_set.api.name }
output "api_client_id" { value = azurerm_user_assigned_identity.api.client_id }
output "api_load_balancer_ip" { value = local.api_lb_ip }
output "web_app_id" { value = azurerm_linux_web_app.storefront.id }
output "web_app_name" { value = azurerm_linux_web_app.storefront.name }
output "web_hostname" { value = azurerm_linux_web_app.storefront.default_hostname }
output "domain_verification_id" { value = azurerm_linux_web_app.storefront.custom_domain_verification_id }
