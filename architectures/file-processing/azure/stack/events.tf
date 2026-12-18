# Defender for Storage publishes one event per scanned blob to this custom topic (Event Grid schema,
# same region as the storage account, reachable from public IPs: private-endpoint-only topics cannot
# receive scan results).
resource "azurerm_eventgrid_topic" "scan_results" {
  name                          = "${local.name}-scan-results"
  location                      = azurerm_resource_group.this.location
  resource_group_name           = azurerm_resource_group.this.name
  input_schema                  = "EventGridSchema"
  local_auth_enabled            = var.event_grid_local_auth_enabled
  public_network_access_enabled = true
  minimum_tls_version           = "1.2"
  tags                          = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.events.id]
  }

  # checkov:skip=CKV_AZURE_193:Defender for Storage can only deliver scan results to topics with public network access.
  # checkov:skip=CKV_AZURE_192:Key auth stays on by default until you confirm Defender publishes without it (event_grid_local_auth_enabled, see README); nothing else holds the key.
}

# Verdicts → storage queue (not straight to the function): the subscription can be created before any code
# is published (an Azure Function endpoint must already exist and answer validation), the queue absorbs
# upload spikes, and the Functions host retries each message before moving it to the poison queue.
resource "azurerm_eventgrid_event_subscription" "scan_results" {
  name                  = "to-processor-queue"
  scope                 = azurerm_eventgrid_topic.scan_results.id
  event_delivery_schema = "EventGridSchema"
  included_event_types  = ["Microsoft.Security.MalwareScanningResult"]

  subject_filter {
    subject_begins_with = "storageAccounts/${azurerm_storage_account.uploads.name}/containers/${azurerm_storage_container.incoming.name}/blobs/"
  }

  storage_queue_endpoint {
    storage_account_id                    = azurerm_storage_account.files.id
    queue_name                            = azurerm_storage_queue.scan_results["scan-results"].name
    queue_message_time_to_live_in_seconds = 604800 # 7 days
  }

  delivery_identity {
    type                   = "UserAssigned"
    user_assigned_identity = azurerm_user_assigned_identity.events.id
  }

  retry_policy {
    max_delivery_attempts = 30
    event_time_to_live    = 1440 # minutes
  }

  # Events Event Grid could not deliver end up as blobs; the dead-letter alert fires on them.
  storage_blob_dead_letter_destination {
    storage_account_id          = azurerm_storage_account.files.id
    storage_blob_container_name = azurerm_storage_container.files["deadletter"].name
  }

  dead_letter_identity {
    type                   = "UserAssigned"
    user_assigned_identity = azurerm_user_assigned_identity.events.id
  }

  depends_on = [
    azurerm_role_assignment.events_queue,
    azurerm_role_assignment.events_deadletter,
  ]
}
