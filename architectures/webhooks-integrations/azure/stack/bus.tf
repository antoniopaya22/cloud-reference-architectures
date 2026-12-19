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

  # checkov:skip=CKV_AZURE_201:Customer-managed keys need the Premium tier (fixed cost per messaging unit); messages are references to inbox items, never the webhook body.
  # checkov:skip=CKV_AZURE_199:Same as above: double encryption is a Premium-only option.
  # checkov:skip=CKV_AZURE_202:The namespace calls no other resource (no CMK on Standard, no forwarding outside it); an identity here would be an unused principal.
  # checkov:skip=CKV_AZURE_204:Standard tier has no private endpoints or IP filtering; local auth is disabled so only Entra ID principals with a role on the queue get in.
}

# One queue for every provider (the minimum option). A message is {"provider", "event_id"}: a reference to
# the inbox item, never the body.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # protected by the namespace lock (deletion_protection)
resource "azurerm_servicebus_queue" "webhooks" {
  name         = local.queue_name
  namespace_id = azurerm_servicebus_namespace.this.id

  # After this many deliveries (each exception in the processor or expired lock) the message moves to
  # $DeadLetterQueue, which raises an alert (monitoring.tf).
  max_delivery_count = var.max_delivery_count
  lock_duration      = var.lock_duration
  # Events nobody processed in time also end up in the dead-letter subqueue instead of vanishing.
  default_message_ttl                  = var.message_ttl
  dead_lettering_on_message_expiration = true

  # MessageId = "<provider>:<event_id>": a second enqueue of the same event within the window is dropped by
  # the broker. It reduces duplicates; the processor's status check is what eliminates them.
  requires_duplicate_detection            = true
  duplicate_detection_history_time_window = var.duplicate_detection_window

  batched_operations_enabled = true
  partitioning_enabled       = false
}
