locals {
  # A fresh scale set lets Azure select the compatible controller for Dsv6.
  api_vmss_name = "${var.name}-api${var.use_dsv6 ? "-dsv6" : ""}"

  api_files = [
    for name in ["package.json", "package-lock.json", "order.mjs", "sql-store.mjs", "server.mjs"] : {
      path        = "/opt/checkout/${name}"
      encoding    = "b64"
      content     = filebase64("${var.api_dir}/${name}")
      permissions = "0644"
    }
  ]
  api_unit = <<-UNIT
    [Unit]
    Description=Northline private checkout API
    After=network-online.target
    Wants=network-online.target

    [Service]
    Type=simple
    User=checkout-lab
    WorkingDirectory=/opt/checkout
    EnvironmentFile=/etc/checkout-api.env
    ExecStart=/opt/checkout-node/bin/node /opt/checkout/server.mjs
    Restart=on-failure
    RestartSec=3
    NoNewPrivileges=yes
    ProtectSystem=strict
    ProtectHome=yes
    PrivateTmp=yes

    [Install]
    WantedBy=multi-user.target
  UNIT
  api_cloud_init = {
    write_files = concat(local.api_files, [
      {
        path        = "/opt/checkout/install-node.sh"
        permissions = "0755"
        encoding    = "b64"
        content     = filebase64(var.install_script)
      },
      {
        path        = "/etc/systemd/system/checkout-api.service"
        permissions = "0644"
        content     = local.api_unit
      },
      {
        path        = "/etc/checkout-api.env"
        permissions = "0600"
        content     = <<-ENV
          PORT=${local.api_port}
          LAB_REGION=${var.location}
          CHECKOUT_DB_HOST=${var.sql_host}
          CHECKOUT_DB_NAME=${var.sql_database}
          CHECKOUT_IDENTITY_CLIENT_ID=${azurerm_user_assigned_identity.api.client_id}
        ENV
      }
    ])
    runcmd = [["bash", "-ec", <<-BOOT
      /opt/checkout/install-node.sh
      id checkout-lab >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin checkout-lab
      systemctl daemon-reload
      systemctl enable --now checkout-api.service
    BOOT
    ]]
  }
}

resource "azurerm_user_assigned_identity" "api" {
  name                = "${var.name}-api-mi"
  resource_group_name = local.resource_group_name
  location            = var.location
  tags                = local.workload_tags
}

resource "azurerm_linux_virtual_machine_scale_set" "api" {
  name                            = local.api_vmss_name
  resource_group_name             = local.resource_group_name
  location                        = var.location
  computer_name_prefix            = local.api_vmss_name
  sku                             = var.vm_size
  instances                       = 2
  admin_username                  = "azureuser"
  disable_password_authentication = true
  zones                           = local.zones
  overprovision                   = false
  upgrade_mode                    = "Manual"
  health_probe_id                 = azurerm_lb_probe.api.id
  encryption_at_host_enabled      = true
  secure_boot_enabled             = true
  vtpm_enabled                    = true
  custom_data                     = base64gzip("#cloud-config\n${yamlencode(local.api_cloud_init)}")
  tags                            = local.workload_tags

  admin_ssh_key {
    username   = "azureuser"
    public_key = var.ssh_public_key
  }
  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.api.id]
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

  network_interface {
    name                          = "private"
    primary                       = true
    enable_accelerated_networking = var.use_dsv6

    ip_configuration {
      name                                   = "private"
      primary                                = true
      subnet_id                              = azurerm_subnet.api.id
      load_balancer_backend_address_pool_ids = [azurerm_lb_backend_address_pool.api.id]
    }
  }

  lifecycle {
    ignore_changes = [instances]
  }

  depends_on = [
    azurerm_subnet_network_security_group_association.api,
    azurerm_subnet_nat_gateway_association.api,
    azurerm_lb_rule.api
  ]
}

resource "azurerm_service_plan" "web" {
  name                   = "${var.name}-web-plan"
  resource_group_name    = local.resource_group_name
  location               = var.location
  os_type                = "Linux"
  sku_name               = "P1v3"
  zone_balancing_enabled = var.zone_redundant
  worker_count           = 2
  tags                   = local.workload_tags

  lifecycle {
    ignore_changes = [worker_count]
  }
}

resource "azurerm_linux_web_app" "storefront" {
  #checkov:skip=CKV_AZURE_222:Traffic Manager and shoppers use the public HTTPS endpoints. SQL and the checkout API are private.
  #checkov:skip=CKV_AZURE_13:Browsing and the routing probe are public. Test order operations require the lab access code.
  #checkov:skip=CKV_AZURE_16:Public storefront uses application-level lab authorization for synthetic orders.
  #checkov:skip=CKV_AZURE_17:Public browsers and Traffic Manager probes use server-authenticated HTTPS.
  #checkov:skip=CKV_AZURE_71:The storefront has no Azure data-plane access. The private checkout APIs use managed identity for SQL.
  #checkov:skip=CKV_AZURE_88:The storefront is stateless and deploys a read-only ZIP package per region.
  #checkov:skip=CKV_AZURE_65:The Linux Node app logs sanitized errors and returns short customer-facing messages.
  #checkov:skip=CKV_AZURE_66:The Linux Node app uses application and HTTP logs rather than IIS request tracing.
  name                                           = "${var.name}-store"
  resource_group_name                            = local.resource_group_name
  location                                       = var.location
  service_plan_id                                = azurerm_service_plan.web.id
  virtual_network_subnet_id                      = azurerm_subnet.web.id
  public_network_access_enabled                  = true
  https_only                                     = true
  client_affinity_enabled                        = false
  ftp_publish_basic_authentication_enabled       = false
  webdeploy_publish_basic_authentication_enabled = false
  tags                                           = local.workload_tags

  app_settings = {
    CHECKOUT_API_ORIGIN      = "http://${local.api_lb_ip}:${local.api_port}"
    LAB_REGION               = var.location
    LAB_REQUIRE_WRITE_KEY    = "1"
    LAB_WRITE_KEY_SHA256     = var.write_access_sha256
    WEBSITE_RUN_FROM_PACKAGE = "1"
  }

  site_config {
    always_on                         = true
    http2_enabled                     = true
    minimum_tls_version               = "1.2"
    scm_minimum_tls_version           = "1.2"
    ftps_state                        = "Disabled"
    health_check_path                 = "/traffic-ready"
    health_check_eviction_time_in_min = 5
    app_command_line                  = "node /home/site/wwwroot/server.mjs"

    application_stack {
      node_version = "22-lts"
    }
  }

  logs {
    application_logs {
      file_system_level = "Information"
    }
    http_logs {
      file_system {
        retention_in_days = 3
        retention_in_mb   = 35
      }
    }
  }
}

resource "azurerm_monitor_autoscale_setting" "regional" {
  for_each = {
    web = { id = azurerm_service_plan.web.id, metric = "CpuPercentage", max = var.web_max_workers }
    api = { id = azurerm_linux_virtual_machine_scale_set.api.id, metric = "Percentage CPU", max = var.api_max_instances }
  }

  name                = "${var.name}-${each.key}-autoscale"
  resource_group_name = local.resource_group_name
  location            = var.location
  target_resource_id  = each.value.id
  tags                = local.workload_tags

  profile {
    name = "checkout-load"
    capacity {
      default = 2
      minimum = 2
      maximum = each.value.max
    }

    dynamic "rule" {
      for_each = {
        out = { operator = "GreaterThan", threshold = 65, direction = "Increase" }
        in  = { operator = "LessThan", threshold = 35, direction = "Decrease" }
      }

      content {
        metric_trigger {
          metric_name        = each.value.metric
          metric_resource_id = each.value.id
          time_grain         = "PT1M"
          statistic          = "Average"
          time_window        = "PT5M"
          time_aggregation   = "Average"
          operator           = rule.value.operator
          threshold          = rule.value.threshold
        }
        scale_action {
          direction = rule.value.direction
          type      = "ChangeCount"
          value     = 1
          cooldown  = "PT5M"
        }
      }
    }
  }
}
