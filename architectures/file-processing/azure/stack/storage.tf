# Two data accounts, following Microsoft's "intermediary storage account as a DMZ" pattern:
#   uploads - untrusted bytes only: the "incoming" container browsers write to with a SAS. Defender scans it.
#   files   - what passed the gate: "clean" and "quarantine" containers, the scan-results queue, the
#             results table and the Event Grid dead letters. Nothing here is writable with a SAS.
# Keeping them apart means Defender scans each upload once (not again when it is moved), the browser-facing
# CORS rules apply to one account only, and nobody holding an upload SAS can reach processed data.
# Both accounts: no shared keys, Entra ID only, customer-managed key, infrastructure encryption.

# tflint-ignore: azurerm_resources_missing_prevent_destroy # holds transient uploads that expire after a few days
resource "azurerm_storage_account" "uploads" {
  name                     = "${substr(local.compact, 0, 12)}upl${local.suffix}"
  location                 = azurerm_resource_group.this.location
  resource_group_name      = azurerm_resource_group.this.name
  account_tier             = "Standard"
  account_replication_type = var.storage_replication_type
  tags                     = var.tags

  min_tls_version                   = "TLS1_2"
  https_traffic_only_enabled        = true
  shared_access_key_enabled         = false # only user delegation SAS (signed with Entra ID) can be issued
  default_to_oauth_authentication   = true
  allow_nested_items_to_be_public   = false
  local_user_enabled                = false
  cross_tenant_replication_enabled  = false
  allowed_copy_scope                = "AAD"
  infrastructure_encryption_enabled = true
  queue_encryption_key_type         = "Account"
  table_encryption_key_type         = "Account"

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.encryption.id]
  }

  customer_managed_key {
    key_vault_key_id          = azurerm_key_vault_key.stack.versionless_id
    user_assigned_identity_id = azurerm_user_assigned_identity.encryption.id
  }

  blob_properties {
    delete_retention_policy {
      days = var.blob_soft_delete_days
    }
    container_delete_retention_policy {
      days = var.blob_soft_delete_days
    }

    # Browsers PUT the file straight here with the SAS the API returns.
    dynamic "cors_rule" {
      for_each = length(var.cors_allowed_origins) > 0 ? [1] : []
      content {
        allowed_origins    = var.cors_allowed_origins
        allowed_methods    = ["PUT", "OPTIONS"]
        allowed_headers    = ["content-type", "x-ms-blob-type", "x-ms-version", "x-ms-client-request-id", "x-ms-blob-content-type"]
        exposed_headers    = ["etag", "x-ms-request-id"]
        max_age_in_seconds = 3600
      }
    }
  }

  sas_policy {
    expiration_period = "0.01:00:00"
  }

  depends_on = [azurerm_role_assignment.encryption_key]

  # checkov:skip=CKV_AZURE_43:Name is derived from project, environment and a suffix; tests assert it is 3-24 lowercase letters and digits.
  # checkov:skip=CKV_AZURE_35:Browsers upload from the internet with a user delegation SAS; the public endpoint is the point of this account. Shared keys are disabled.
  # checkov:skip=CKV_AZURE_59:Same as above.
  # checkov:skip=CKV2_AZURE_33:Same as above: a private endpoint would cut off the browsers.
  # checkov:skip=CKV_AZURE_33:No queues in this account.
  # checkov:skip=CKV_AZURE_206:Uploads live for minutes to days; ZRS in prod via storage_replication_type, geo-replication buys nothing.
  # checkov:skip=CKV2_AZURE_38:Soft delete is on for blobs and containers; the check cannot resolve blob_soft_delete_days, which each environment sets (7 and 30 days).
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # protected by the account lock in prod (deletion_protection)
resource "azurerm_storage_account" "files" {
  name                     = "${substr(local.compact, 0, 12)}dat${local.suffix}"
  location                 = azurerm_resource_group.this.location
  resource_group_name      = azurerm_resource_group.this.name
  account_tier             = "Standard"
  account_replication_type = var.storage_replication_type
  tags                     = var.tags

  min_tls_version                   = "TLS1_2"
  https_traffic_only_enabled        = true
  shared_access_key_enabled         = false
  default_to_oauth_authentication   = true
  allow_nested_items_to_be_public   = false
  local_user_enabled                = false
  cross_tenant_replication_enabled  = false
  allowed_copy_scope                = "AAD" # the processor copies from the uploads account of the same tenant
  infrastructure_encryption_enabled = true
  queue_encryption_key_type         = "Account" # queue and table on the stack key too
  table_encryption_key_type         = "Account"

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.encryption.id]
  }

  customer_managed_key {
    key_vault_key_id          = azurerm_key_vault_key.stack.versionless_id
    user_assigned_identity_id = azurerm_user_assigned_identity.encryption.id
  }

  blob_properties {
    delete_retention_policy {
      days = var.blob_soft_delete_days
    }
    container_delete_retention_policy {
      days = var.blob_soft_delete_days
    }
  }

  sas_policy {
    expiration_period = "0.01:00:00"
  }

  depends_on = [azurerm_role_assignment.encryption_key]

  # checkov:skip=CKV_AZURE_43:Name is derived from project, environment and a suffix; tests assert it is 3-24 lowercase letters and digits.
  # checkov:skip=CKV_AZURE_35:Flex Consumption without VNet integration reaches it over the public endpoint; access is Entra ID only (shared keys disabled).
  # checkov:skip=CKV_AZURE_59:Same as above.
  # checkov:skip=CKV2_AZURE_33:Same as above: private endpoints come with VNet integration.
  # checkov:skip=CKV_AZURE_33:Queue reads and writes are logged by the queue service diagnostic setting (monitoring.tf); the check wants classic Storage Analytics, which needs shared keys.
  # checkov:skip=CKV_AZURE_206:ZRS in prod via storage_replication_type; geo-replication is a disaster-recovery decision (see the disaster-recovery case).
  # checkov:skip=CKV2_AZURE_38:Soft delete is on for blobs and containers; the check cannot resolve blob_soft_delete_days, which each environment sets (7 and 30 days).
}

# --- Containers ----------------------------------------------------------------------------------

# tflint-ignore: azurerm_resources_missing_prevent_destroy # transient uploads
resource "azurerm_storage_container" "incoming" {
  name                  = "incoming"
  storage_account_id    = azurerm_storage_account.uploads.id
  container_access_type = "private"

  # checkov:skip=CKV2_AZURE_21:Blob reads and writes are logged by the blob service diagnostic setting (monitoring.tf); the check wants Storage Insights, which needs shared keys.
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # protected by the account lock (deletion_protection)
resource "azurerm_storage_container" "files" {
  for_each = toset(["clean", "quarantine", "deadletter"])

  name                  = each.key
  storage_account_id    = azurerm_storage_account.files.id
  container_access_type = "private"

  # checkov:skip=CKV2_AZURE_21:Blob reads and writes are logged by the blob service diagnostic setting (monitoring.tf); the check wants Storage Insights, which needs shared keys.
}

# --- Queue and table -----------------------------------------------------------------------------

# Event Grid drops each scan result here; the processor's queue trigger reads it. The poison queue is
# created up front so the Functions host only needs to write to it, not to create queues.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # in-flight messages only; protected by the account lock (deletion_protection)
resource "azurerm_storage_queue" "scan_results" {
  for_each = toset(["scan-results", "scan-results-poison"])

  name               = each.key
  storage_account_id = azurerm_storage_account.files.id
}

# File status and extracted text: PartitionKey = tenant, RowKey = file id.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # protected by the account lock (deletion_protection)
resource "azurerm_storage_table" "files" {
  name               = "files"
  storage_account_id = azurerm_storage_account.files.id

  # checkov:skip=CKV2_AZURE_20:Table reads and writes are logged by the table service diagnostic setting (monitoring.tf); the check wants classic Storage Analytics, which needs shared keys.
}

locals {
  # Resource Manager scopes for data-plane role assignments, one container/queue/table at a time.
  incoming_scope   = "${azurerm_storage_account.uploads.id}/blobServices/default/containers/${azurerm_storage_container.incoming.name}"
  files_containers = { for k, c in azurerm_storage_container.files : k => "${azurerm_storage_account.files.id}/blobServices/default/containers/${c.name}" }
  queue_scopes     = { for k, q in azurerm_storage_queue.scan_results : k => "${azurerm_storage_account.files.id}/queueServices/default/queues/${q.name}" }
  table_scope      = "${azurerm_storage_account.files.id}/tableServices/default/tables/${azurerm_storage_table.files.name}"
}

# --- Lifecycle -----------------------------------------------------------------------------------
# Block blobs have no "abort incomplete multipart upload" rule: blocks staged without a Put Block List
# are garbage-collected by the service after seven days and are not billed as blobs.

resource "azurerm_storage_management_policy" "uploads" {
  storage_account_id = azurerm_storage_account.uploads.id

  # Clean and malicious files are moved out within minutes. Whatever is left was never uploaded completely,
  # never scanned, not scannable (Not Scanned/Error) or sent to review.
  rule {
    name    = "expire-unconfirmed"
    enabled = true
    filters {
      blob_types   = ["blockBlob"]
      prefix_match = ["incoming/"]
    }
    actions {
      base_blob {
        delete_after_days_since_creation_greater_than = var.incoming_retention_days
      }
    }
  }
}

resource "azurerm_storage_management_policy" "files" {
  storage_account_id = azurerm_storage_account.files.id

  rule {
    name    = "expire-quarantine"
    enabled = true
    filters {
      blob_types   = ["blockBlob"]
      prefix_match = ["quarantine/"]
    }
    actions {
      base_blob {
        delete_after_days_since_creation_greater_than = var.quarantine_retention_days
      }
    }
  }

  rule {
    name    = "expire-clean-originals"
    enabled = true
    filters {
      blob_types   = ["blockBlob"]
      prefix_match = ["clean/"]
    }
    actions {
      base_blob {
        delete_after_days_since_creation_greater_than = var.clean_retention_days
      }
    }
  }

  rule {
    name    = "expire-dead-letters"
    enabled = true
    filters {
      blob_types   = ["blockBlob"]
      prefix_match = ["deadletter/"]
    }
    actions {
      base_blob {
        delete_after_days_since_creation_greater_than = 30
      }
    }
  }
}

# --- Malware scanning: the gate ------------------------------------------------------------------

# Defender for Storage scans every blob written to the uploads account and publishes the verdict to the
# scan-results topic. The processor acts on that event only; blob index tags are written too but are not
# tamper-proof, so nothing relies on them.
resource "azurerm_security_center_storage_defender" "uploads" {
  storage_account_id                          = azurerm_storage_account.uploads.id
  override_subscription_settings_enabled      = true
  malware_scanning_on_upload_enabled          = true
  malware_scanning_on_upload_cap_gb_per_month = var.malware_scan_cap_gb_per_month
  scan_results_event_grid_topic_id            = azurerm_eventgrid_topic.scan_results.id
  sensitive_data_discovery_enabled            = false # billed separately; turn on if uploads carry personal data
}

resource "azurerm_management_lock" "files" {
  count = var.deletion_protection ? 1 : 0

  name       = "${local.name}-files-no-delete"
  scope      = azurerm_storage_account.files.id
  lock_level = "CanNotDelete"
  notes      = "Holds the results table, clean originals and quarantine; remove the lock deliberately before deleting."
}
