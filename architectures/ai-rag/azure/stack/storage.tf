# Source documents. Each blob carries its access list in the "allowed_groups" metadata (comma-separated
# Entra ID group object IDs); a blob without it is never indexed. Upload, overwrite and delete events go
# through Event Grid to a queue that drives the ingestion job.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # versioning and soft delete keep documents recoverable; prod has the resource group lock
resource "azurerm_storage_account" "docs" {
  name                     = local.storage_name
  location                 = azurerm_resource_group.this.location
  resource_group_name      = azurerm_resource_group.this.name
  account_tier             = "Standard"
  account_replication_type = var.storage_replication_type
  tags                     = var.tags

  min_tls_version                   = "TLS1_2"
  https_traffic_only_enabled        = true
  shared_access_key_enabled         = false # Entra ID only
  default_to_oauth_authentication   = true
  allow_nested_items_to_be_public   = false
  local_user_enabled                = false
  cross_tenant_replication_enabled  = false
  infrastructure_encryption_enabled = true
  queue_encryption_key_type         = "Account" # the queue is encrypted with the stack key too
  table_encryption_key_type         = "Account"

  # Apps use the private endpoints. The firewall admits only the deployers' ranges (to upload documents)
  # and trusted Azure services (Event Grid delivering to the queue with its identity).
  public_network_access = "Enabled"
  network_rules {
    default_action = "Deny"
    bypass         = ["AzureServices"]
    ip_rules       = var.deployer_ip_ranges
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.encryption.id]
  }

  customer_managed_key {
    key_vault_key_id          = azurerm_key_vault_key.stack.versionless_id
    user_assigned_identity_id = azurerm_user_assigned_identity.encryption.id
  }

  blob_properties {
    versioning_enabled = true
    delete_retention_policy {
      days = var.document_retention_days
    }
    container_delete_retention_policy {
      days = var.document_retention_days
    }
  }

  sas_policy {
    expiration_period = "0.01:00:00"
  }

  depends_on = [azurerm_role_assignment.encryption_key]

  # checkov:skip=CKV_AZURE_43:Name is derived from project, environment and a suffix; tests assert it is 3-24 lowercase letters and digits.
  # checkov:skip=CKV_AZURE_59:Public network access stays on only so the firewall can admit deployer_ip_ranges and trusted services; default action is Deny and apps use private endpoints.
  # checkov:skip=CKV_AZURE_33:Queue operations are logged by the queue service diagnostic setting (monitoring.tf); classic Storage Analytics logging needs the shared key this account disables.
  # checkov:skip=CKV_AZURE_206:Replication is set per environment (storage_replication_type); documents can be re-uploaded from their source system.
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # protected by soft delete and versioning
resource "azurerm_storage_container" "docs" {
  name                  = "documents"
  storage_account_id    = azurerm_storage_account.docs.id
  container_access_type = "private"

  # checkov:skip=CKV2_AZURE_21:Blob reads and writes are logged by the blob service diagnostic setting (monitoring.tf); the check wants classic Storage Analytics, which needs the shared key this account disables.
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # holds transient blob events; Event Grid retries and documents can be re-queued by re-uploading
resource "azurerm_storage_queue" "ingest" {
  name               = "ingest"
  storage_account_id = azurerm_storage_account.docs.id
}

# Blob events → queue. Event Grid delivers with its own identity (no SAS, no keys).
resource "azurerm_eventgrid_system_topic" "docs" {
  name                = "${local.name}-docs-events"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  source_resource_id  = azurerm_storage_account.docs.id
  topic_type          = "Microsoft.Storage.StorageAccounts"
  tags                = var.tags

  identity {
    type = "SystemAssigned"
  }
}

resource "azurerm_eventgrid_system_topic_event_subscription" "ingest" {
  name                = "to-ingest-queue"
  system_topic        = azurerm_eventgrid_system_topic.docs.name
  resource_group_name = azurerm_resource_group.this.name

  included_event_types = ["Microsoft.Storage.BlobCreated", "Microsoft.Storage.BlobDeleted"]

  subject_filter {
    subject_begins_with = "/blobServices/default/containers/${azurerm_storage_container.docs.name}/"
  }

  delivery_identity {
    type = "SystemAssigned"
  }

  storage_queue_endpoint {
    storage_account_id                    = azurerm_storage_account.docs.id
    queue_name                            = azurerm_storage_queue.ingest.name
    queue_message_time_to_live_in_seconds = 604800 # 7 days
  }

  retry_policy {
    max_delivery_attempts = 30
    event_time_to_live    = 1440
  }

  depends_on = [azurerm_role_assignment.events_to_queue]
}
