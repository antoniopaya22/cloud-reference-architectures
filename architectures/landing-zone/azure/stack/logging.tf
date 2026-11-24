# Central Log Analytics workspace in the management subscription (the provider's subscription).
resource "azurerm_resource_group" "management" {
  name     = "${local.name}-management"
  location = var.location
  tags     = var.tags
}

resource "azurerm_log_analytics_workspace" "central" {
  name                = "${local.name}-logs"
  location            = azurerm_resource_group.management.location
  resource_group_name = azurerm_resource_group.management.name
  sku                 = "PerGB2018"
  retention_in_days   = var.log_retention_days
  daily_quota_gb      = var.log_daily_quota_gb

  # Entra ID only: no workspace shared keys for agents or queries.
  local_authentication_enabled = false

  tags = var.tags
}
