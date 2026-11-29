terraform {
  required_providers {
    azurerm = {
      source = "hashicorp/azurerm"
    }
  }
}

variable "name" { type = string }
variable "location" { type = string }
variable "address_space" { type = string }
variable "ssh_public_key" { type = string }
variable "write_access_sha256" { type = string }
variable "sql_host" { type = string }
variable "sql_database" { type = string }
variable "vm_size" { type = string }
variable "use_dsv6" {
  type        = bool
  default     = false
  description = "Use the Dsv6 scale set name and enable Accelerated Networking."
}
variable "api_max_instances" {
  type        = number
  default     = 4
  description = "Maximum checkout scale set instances for Azure Monitor autoscale."
}
variable "zone_redundant" { type = bool }
variable "web_max_workers" { type = number }
variable "tags" { type = map(string) }
variable "api_dir" { type = string }
variable "install_script" { type = string }
variable "sql_source_cidrs" { type = list(string) }


variable "use_bootstrapped_group" {
  type = bool
}
