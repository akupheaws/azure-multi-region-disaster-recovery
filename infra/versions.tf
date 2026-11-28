terraform {
  required_version = ">= 1.9.0, < 2.0.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

provider "azurerm" {
  features {}
  subscription_id                 = var.subscription_id
  resource_provider_registrations = var.use_bootstrapped_groups ? "none" : "legacy"
  resource_providers_to_register  = var.use_bootstrapped_groups ? [] : ["Microsoft.LoadTestService"]
}
