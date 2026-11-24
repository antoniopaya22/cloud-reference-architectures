data "azurerm_client_config" "current" {}

locals {
  name = "${var.project}-${var.environment}"

  # Globally unique names with tight character rules get a short, stable suffix derived from the
  # subscription and the stack name (no random resource, so re-applies never rename anything).
  suffix = substr(sha1("${data.azurerm_client_config.current.subscription_id}/${local.name}"), 0, 4)

  # Storage accounts: 3-24 lowercase letters and digits.
  storage_name = "${substr(replace(local.name, "-", ""), 0, 17)}web${local.suffix}"
  # Key Vault: 3-24 letters, digits and single hyphens.
  key_vault_name = "${trimsuffix(substr(local.name, 0, 15), "-")}-kv-${local.suffix}"
  # Front Door WAF policies: letters and digits only.
  waf_name = "${replace(local.name, "-", "")}waf"
}

resource "azurerm_resource_group" "this" {
  name     = "${local.name}-web-app"
  location = var.location
  tags     = var.tags

  lifecycle {
    precondition {
      condition     = length(local.name) <= 28
      error_message = "project and environment together must stay within 27 characters: container app names are limited to 32."
    }
  }
}

# Prod: a delete lock on the whole resource group (database, vault, cache, Front Door).
resource "azurerm_management_lock" "this" {
  count = var.delete_lock ? 1 : 0

  name       = "${local.name}-do-not-delete"
  scope      = azurerm_resource_group.this.id
  lock_level = "CanNotDelete"
  notes      = "Remove this lock deliberately before destroying the environment."
}

resource "azurerm_log_analytics_workspace" "this" {
  name                = "${local.name}-logs"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = "PerGB2018"
  retention_in_days   = var.log_retention_days
  tags                = var.tags
}
