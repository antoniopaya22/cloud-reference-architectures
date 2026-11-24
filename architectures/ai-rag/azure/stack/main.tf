data "azurerm_client_config" "current" {}

locals {
  name = "${var.project}-${var.environment}"

  # Search, Foundry, Key Vault and storage names are global DNS names. A short suffix derived from the
  # subscription and the stack name keeps them unique and stable across plans (like ARM's uniqueString()).
  suffix  = substr(sha256("${data.azurerm_client_config.current.subscription_id}/${local.name}"), 0, 6)
  compact = replace(local.name, "-", "")

  storage_name   = "${substr(local.compact, 0, 14)}doc${local.suffix}" # 3-24 lowercase letters and digits
  key_vault_name = "${substr(local.compact, 0, 14)}kv${local.suffix}"  # 3-24 characters
  ai_name        = "${local.name}-ai-${local.suffix}"                  # also the custom subdomain
  search_name    = "${local.name}-srch-${local.suffix}"

  # The index is created by `ingest.py create-index` (src/ingest), not by Terraform.
  search_index = "documents"
}

resource "azurerm_resource_group" "this" {
  name     = "${local.name}-ai-rag"
  location = var.location
  tags     = var.tags

  lifecycle {
    precondition {
      condition     = length(local.name) <= 21
      error_message = "project and environment together must stay within 21 characters: container app and job names (<name>-rag-ingest) are limited to 32."
    }
  }
}

# Prod: a delete lock on the whole resource group (documents, index, model account, vault).
resource "azurerm_management_lock" "this" {
  count = var.delete_lock ? 1 : 0

  name       = "${local.name}-do-not-delete"
  scope      = azurerm_resource_group.this.id
  lock_level = "CanNotDelete"
  notes      = "Remove this lock deliberately before destroying the environment."
}
