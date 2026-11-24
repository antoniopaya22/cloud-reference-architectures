# Service Bus Standard: per-operation billing, a dead-letter subqueue on every queue, Entra ID only.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # deletion_protection puts a CanNotDelete lock per environment; prevent_destroy cannot vary per environment
resource "azurerm_servicebus_namespace" "this" {
  name                          = "${local.name}-sb-${local.suffix}"
  location                      = azurerm_resource_group.this.location
  resource_group_name           = azurerm_resource_group.this.name
  sku                           = "Standard"
  local_auth_enabled            = false # no SAS keys or connection strings: data plane only through Entra ID RBAC
  minimum_tls_version           = "1.2"
  public_network_access_enabled = true # Standard has no private endpoints; access is Entra ID only
  tags                          = var.tags

  # checkov:skip=CKV_AZURE_201:Customer-managed keys need the Premium tier (fixed cost per messaging unit); messages are references to blobs, never the data itself.
  # checkov:skip=CKV_AZURE_199:Same as above: double encryption is a Premium-only option.
  # checkov:skip=CKV_AZURE_202:The namespace calls no other resource (no CMK on Standard, no forwarding outside it); an identity here would be an unused principal.
  # checkov:skip=CKV_AZURE_204:Standard tier has no private endpoints or IP filtering; local auth is disabled so only Entra ID principals with a role on the queue get in.
}

# One queue for every job type. A message carries a job_id and parameters, never the payload.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # protected by the namespace lock (deletion_protection)
resource "azurerm_servicebus_queue" "jobs" {
  name         = local.queue_name
  namespace_id = azurerm_servicebus_namespace.this.id

  # After this many deliveries (each failed attempt or expired lock) the message moves to $DeadLetterQueue.
  max_delivery_count = var.queue_max_delivery_count
  # Peek-lock: a message stays invisible to other receivers this long; the worker renews it for long jobs.
  lock_duration = var.queue_lock_duration
  # Jobs nobody picked up in time also end up in the dead-letter subqueue instead of vanishing.
  default_message_ttl                  = var.queue_message_ttl
  dead_lettering_on_message_expiration = true

  # MessageId = job_id: a second enqueue of the same job within the window is dropped by the broker.
  # This is what keeps a retried scheduler run (job_id "nightly-report:<date>") from enqueuing twice.
  requires_duplicate_detection            = true
  duplicate_detection_history_time_window = var.queue_duplicate_detection_window

  batched_operations_enabled = true
  partitioning_enabled       = false
}
