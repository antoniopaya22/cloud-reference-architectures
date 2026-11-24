locals {
  name = "${var.project}-${var.environment}"

  # Function App, API Management, Cosmos DB, Key Vault and storage names are global DNS names.
  # A short suffix derived from the subscription and the name keeps them unique and stable
  # across plans (the same idea as ARM's uniqueString()).
  suffix  = substr(sha256("${data.azurerm_client_config.current.subscription_id}/${local.name}"), 0, 6)
  compact = replace(local.name, "-", "")
}

data "azurerm_client_config" "current" {}

resource "azurerm_resource_group" "this" {
  name     = "${local.name}-serverless-api"
  location = var.location
  tags     = var.tags
}
