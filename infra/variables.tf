variable "subscription_id" {
  type        = string
  description = "Subscription for this isolated, billable lab."
}

variable "prefix" {
  type        = string
  description = "Globally unique name prefix for the Web Apps, SQL servers, and Traffic Manager."
  validation {
    condition     = can(regex("^[a-z][a-z0-9]{4,17}$", var.prefix))
    error_message = "Use 5–18 lowercase letters and digits, starting with a letter."
  }
}

variable "ssh_public_key" {
  type        = string
  description = "VM provisioning public key. The network security group blocks inbound SSH."
}

variable "write_access_sha256" {
  type        = string
  description = "Lowercase SHA-256 digest of the random code used for Azure demo orders."
  validation {
    condition     = can(regex("^[0-9a-f]{64}$", trimspace(var.write_access_sha256)))
    error_message = "Provide a lowercase SHA-256 digest."
  }
}

variable "bootstrap_sql" {
  type        = bool
  default     = false
  description = "Create the temporary private SQL initialization VM."
}

variable "vm_size" {
  type        = string
  default     = "Standard_D2s_v6"
  description = "Default VM size for the checkout API and temporary bootstrap VM."
}

variable "vm_size_overrides" {
  type        = map(string)
  default     = {}
  description = "VM size overrides keyed by deployment region. The SQL initialization VM uses the East US 2 size."

  validation {
    condition = alltrue([
      for region, size in var.vm_size_overrides :
      contains(["eastus2", "centralus"], region) && can(regex("(?i)^Standard_[a-z0-9_]+$", size))
    ])
    error_message = "Use eastus2 or centralus as the key and an Azure Standard VM size as the value."
  }
}

variable "sql_sku" {
  type        = string
  default     = "GP_Gen5_2"
  description = "Provisioned vCore SKU used in both SQL regions."
}

variable "zone_redundant" {
  type        = bool
  default     = true
  description = "Use zone redundancy for App Service, VMSS, load balancers, and SQL."
}

variable "web_max_workers" {
  type        = number
  default     = 4
  description = "Upper bound for Azure Monitor App Service scale-out per region."
  validation {
    condition     = var.web_max_workers >= 2 && var.web_max_workers <= 10 && floor(var.web_max_workers) == var.web_max_workers
    error_message = "Choose a whole number from 2 through 10."
  }
}


variable "use_bootstrapped_groups" {
  type        = bool
  default     = false
  description = "Use the resource-group scopes managed by ci-bootstrap instead of creating groups in workload state."
}
