data "azurerm_client_config" "current" {}

locals {
  name = "${var.project}-${var.environment}"

  # Globally unique names with tight character rules get a short, stable suffix derived from the
  # subscription and the stack name (no random resource, so re-applies never rename anything).
  suffix  = substr(sha1("${data.azurerm_client_config.current.subscription_id}/${local.name}"), 0, 4)
  compact = replace(local.name, "-", "")

  # Storage accounts: 3-24 lowercase letters and digits.
  site_storage_name = "${substr(local.compact, 0, 16)}site${local.suffix}"
  fn_storage_name   = "${substr(local.compact, 0, 18)}fn${local.suffix}"
  # Key Vault: 3-24 letters, digits and single hyphens.
  key_vault_name = "${trimsuffix(substr(local.name, 0, 15), "-")}-kv-${local.suffix}"
  # Front Door WAF policies: letters and digits only.
  waf_name = "${local.compact}waf"

  # Front Door path conditions compare without the leading slash.
  assets_prefix = trimprefix(var.assets_path, "/")

  # The form accepts posts only from the site's own host names.
  allowed_origins = compact([
    "https://${azurerm_cdn_frontdoor_endpoint.this.host_name}",
    var.custom_domain == "" ? "" : "https://${var.custom_domain}",
  ])
}

resource "azurerm_resource_group" "this" {
  name     = "${local.name}-static-site"
  location = var.location
  tags     = var.tags
}

# Prod: a delete lock on the whole resource group (Front Door, storage with submissions, vault).
resource "azurerm_management_lock" "this" {
  count = var.delete_lock ? 1 : 0

  name       = "${local.name}-do-not-delete"
  scope      = azurerm_resource_group.this.id
  lock_level = "CanNotDelete"
  notes      = "Remove this lock deliberately before destroying the environment."
}

resource "azurerm_log_analytics_workspace" "this" {
  name                         = "${local.name}-static-site-logs"
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  sku                          = "PerGB2018"
  retention_in_days            = var.log_retention_days
  local_authentication_enabled = false
  tags                         = var.tags
}

resource "azurerm_application_insights" "this" {
  name                         = "${local.name}-static-site-appi"
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  workspace_id                 = azurerm_log_analytics_workspace.this.id
  application_type             = "web"
  local_authentication_enabled = false # ingestion only with Entra ID tokens
  tags                         = var.tags
}
