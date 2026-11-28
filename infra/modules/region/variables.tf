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
variable "zone_redundant" { type = bool }
variable "web_max_workers" { type = number }
variable "tags" { type = map(string) }
variable "api_dir" { type = string }
variable "install_script" { type = string }
variable "sql_source_cidrs" { type = list(string) }


variable "use_bootstrapped_group" {
  type = bool
}
