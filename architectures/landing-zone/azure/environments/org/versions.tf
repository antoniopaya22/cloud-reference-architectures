terraform {
  required_version = ">= 1.11"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.15"
    }
  }
}

# Authenticated in the management subscription, with an identity that holds Owner on the parent
# management group (management groups, policy and role assignments are tenant-scoped resources).
provider "azurerm" {
  subscription_id     = var.subscription_id
  storage_use_azuread = true

  features {
    subscription {
      # Removing a subscription from the map must never cancel it.
      prevent_cancellation_on_destroy = true
    }
  }
}
