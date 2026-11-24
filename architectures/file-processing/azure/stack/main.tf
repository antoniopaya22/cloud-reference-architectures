locals {
  name = "${var.project}-${var.environment}"

  # Storage accounts, function apps, Key Vault and the Document Intelligence subdomain are global DNS names.
  # A short suffix derived from the subscription and the name keeps them unique and stable across plans
  # (the same idea as ARM's uniqueString()).
  suffix  = substr(sha256("${data.azurerm_client_config.current.subscription_id}/${local.name}"), 0, 6)
  compact = replace(local.name, "-", "")

  # The two function apps; each gets its own plan, host storage account and identity.
  apps = {
    api       = { short = "api" }
    processor = { short = "prc" }
  }

  allowed_content_types = ["application/pdf", "image/png", "image/jpeg", "image/tiff"]
}

data "azurerm_client_config" "current" {}

resource "azurerm_resource_group" "this" {
  name     = "${local.name}-file-processing"
  location = var.location
  tags     = var.tags
}
