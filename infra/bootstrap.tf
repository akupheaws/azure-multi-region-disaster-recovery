locals {
  bootstrap_cloud_init = {
    write_files = concat(
      [
        for file in ["package.json", "package-lock.json", "order.mjs", "sql-store.mjs", "bootstrap.mjs"] : {
          path        = "/opt/checkout/${file}"
          encoding    = "b64"
          content     = filebase64("${local.api_dir}/${file}")
          permissions = "0644"
        }
      ],
      [
        {
          path        = "/opt/checkout/schema.sql"
          encoding    = "b64"
          content     = filebase64("${path.module}/../sql/schema.sql")
          permissions = "0644"
        },
        {
          path        = "/opt/checkout/install-node.sh"
          encoding    = "b64"
          content     = filebase64(local.init_script)
          permissions = "0755"
        },
        {
          path        = "/etc/checkout-init.env"
          permissions = "0600"
          content     = <<-ENV
            export CHECKOUT_DB_HOST='${azurerm_mssql_server.checkout[local.primary].fully_qualified_domain_name}'
            export CHECKOUT_DB_NAME='${local.database_name}'
            export CHECKOUT_IDENTITY_CLIENT_ID='${azurerm_user_assigned_identity.sql_bootstrap.client_id}'
            export RUNTIME_CLIENT_IDS='${jsonencode({ for k, r in module.region : k => r.api_client_id })}'
          ENV
        }
      ]
    )
    runcmd = [["bash", "-ec", <<-BOOT
      /opt/checkout/install-node.sh
      source /etc/checkout-init.env
      /opt/checkout-node/bin/node /opt/checkout/bootstrap.mjs
      touch /var/lib/checkout-sql-ready
    BOOT
    ]]
  }
}

resource "azurerm_network_interface" "sql_bootstrap" {
  count = var.bootstrap_sql ? 1 : 0

  name                           = "${local.sql_init_name}-nic"
  resource_group_name            = module.region[local.primary].resource_group
  location                       = local.primary
  accelerated_networking_enabled = local.use_dsv6[local.primary]
  tags                           = local.tags

  ip_configuration {
    name                          = "private"
    subnet_id                     = module.region[local.primary].api_subnet_id
    private_ip_address_allocation = "Dynamic"
  }
}

resource "azurerm_linux_virtual_machine" "sql_bootstrap" {
  count = var.bootstrap_sql ? 1 : 0

  name                            = local.sql_init_name
  resource_group_name             = module.region[local.primary].resource_group
  location                        = local.primary
  size                            = local.vm_sizes[local.primary]
  disk_controller_type            = local.use_dsv6[local.primary] ? "NVMe" : null
  admin_username                  = "azureuser"
  disable_password_authentication = true
  encryption_at_host_enabled      = true
  secure_boot_enabled             = true
  vtpm_enabled                    = true
  network_interface_ids           = [azurerm_network_interface.sql_bootstrap[0].id]
  custom_data                     = base64gzip("#cloud-config\n${yamlencode(local.bootstrap_cloud_init)}")
  tags                            = local.tags

  admin_ssh_key {
    username   = "azureuser"
    public_key = var.ssh_public_key
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.sql_bootstrap.id]
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
  }

  boot_diagnostics {}

  depends_on = [
    azurerm_mssql_failover_group.checkout,
    azurerm_private_endpoint.sql,
    azurerm_private_dns_zone_virtual_network_link.sql
  ]
}
