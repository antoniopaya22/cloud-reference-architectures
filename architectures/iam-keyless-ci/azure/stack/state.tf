# Remote state for every stack: one container, one blob per stack and environment
# (<project>/<case>/<env>.tfstate), locked with a blob lease, reached with Entra ID only.
resource "azurerm_storage_account" "state" {
  name                     = local.state_account
  resource_group_name      = azurerm_resource_group.this.name
  location                 = azurerm_resource_group.this.location
  account_kind             = "StorageV2"
  account_tier             = "Standard"
  account_replication_type = var.state_replication_type

  min_tls_version                   = "TLS1_2"
  https_traffic_only_enabled        = true
  shared_access_key_enabled         = false # Entra ID only: no account keys, no account SAS
  default_to_oauth_authentication   = true
  allow_nested_items_to_be_public   = false
  local_user_enabled                = false
  sftp_enabled                      = false
  cross_tenant_replication_enabled  = false
  infrastructure_encryption_enabled = true

  # GitHub-hosted runners reach the account over its public endpoint; list ranges to close it to
  # everything else (self-hosted runners with a private endpoint are the stricter alternative).
  public_network_access = "Enabled"
  network_rules {
    default_action = length(var.allowed_ip_ranges) > 0 ? "Deny" : "Allow"
    ip_rules       = var.allowed_ip_ranges
    bypass         = ["AzureServices"]
  }

  blob_properties {
    versioning_enabled  = true
    change_feed_enabled = true

    delete_retention_policy {
      days = var.soft_delete_days
    }
    container_delete_retention_policy {
      days = var.soft_delete_days
    }
  }

  # User delegation SAS still exists without shared keys; keep any such token short-lived.
  sas_policy {
    expiration_period = "00.01:00:00"
    expiration_action = "Block"
  }

  tags = var.tags

  # Every stack's state lives here. To really remove it, delete this block and the locks first.
  lifecycle {
    prevent_destroy = true
  }

  # checkov:skip=CKV_AZURE_35:GitHub-hosted runners have no fixed egress IPs; default action becomes Deny as soon as allowed_ip_ranges is set. Access is Entra ID only (shared keys disabled).
  # checkov:skip=CKV_AZURE_59:Same as above: the public endpoint is how GitHub-hosted runners reach state.
  # checkov:skip=CKV2_AZURE_33:A private endpoint needs runners inside your network; use one with self-hosted runners.
  # checkov:skip=CKV2_AZURE_1:Microsoft-managed keys plus infrastructure encryption; a customer-managed key needs a Key Vault that itself would need bootstrapping.
  # checkov:skip=CKV_AZURE_33:No queues are used in this account.
}

resource "azurerm_storage_container" "state" {
  name                  = "tfstate"
  storage_account_id    = azurerm_storage_account.state.id
  container_access_type = "private"

  lifecycle {
    prevent_destroy = true
  }

  # checkov:skip=CKV2_AZURE_21:Blob reads and writes go to Log Analytics through the blob service diagnostic setting (log_analytics_workspace_id); the check wants classic Storage Analytics logging, which needs the shared key this account disables.
}

# This stack's own state lives in a container that neither CI identity has any role on.
resource "azurerm_storage_container" "bootstrap" {
  name                  = "tfstate-bootstrap"
  storage_account_id    = azurerm_storage_account.state.id
  container_access_type = "private"

  lifecycle {
    prevent_destroy = true
  }

  # checkov:skip=CKV2_AZURE_21:Blob reads and writes go to Log Analytics through the blob service diagnostic setting (log_analytics_workspace_id); the check wants classic Storage Analytics logging, which needs the shared key this account disables.
}

# use_azuread_auth needs a data-plane role even for an Owner: the person applying this stack gets one
# on the bootstrap container only.
resource "azurerm_role_assignment" "deployer_bootstrap_state" {
  count = var.grant_deployer_state_access ? 1 : 0

  scope                = azurerm_storage_container.bootstrap.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = data.azurerm_client_config.current.object_id
}

# Every apply writes a new blob version; old ones are a recovery point for a while, then go.
resource "azurerm_storage_management_policy" "state" {
  storage_account_id = azurerm_storage_account.state.id

  rule {
    name    = "expire-old-state-versions"
    enabled = true
    filters {
      blob_types = ["blockBlob"]
    }
    actions {
      version {
        delete_after_days_since_creation = var.noncurrent_version_days
      }
    }
  }
}

# Who read or wrote which state, for the audit trail. Off unless a workspace is given, because a
# workspace usually lives in a central subscription the bootstrap does not own.
resource "azurerm_monitor_diagnostic_setting" "state_blobs" {
  count = var.log_analytics_workspace_id != "" ? 1 : 0

  name                       = "state-access"
  target_resource_id         = "${azurerm_storage_account.state.id}/blobServices/default"
  log_analytics_workspace_id = var.log_analytics_workspace_id

  enabled_log {
    category = "StorageRead"
  }
  enabled_log {
    category = "StorageWrite"
  }
  enabled_log {
    category = "StorageDelete"
  }
}

# Shared keys stay off even for someone with Contributor on this group: the built-in policy
# "Storage accounts should prevent shared key access" in Deny mode refuses the change.
resource "azurerm_resource_group_policy_assignment" "deny_shared_key" {
  name                 = "${local.name}-deny-shared-key"
  display_name         = "State storage must not accept shared keys"
  resource_group_id    = azurerm_resource_group.this.id
  policy_definition_id = "/providers/Microsoft.Authorization/policyDefinitions/8c6a50c6-9ffd-4ae7-986f-5fa6111f9a54"
  parameters = jsonencode({
    effect = { value = "Deny" }
  })
}
