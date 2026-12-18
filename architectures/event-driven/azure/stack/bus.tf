# Service Bus Standard: one topic, one subscription per consumer. Each subscription is an independent copy
# of the stream with its own lock, retry count and dead-letter queue, so one slow consumer only grows its
# own backlog. Entra ID only (SAS keys disabled), TLS 1.2 minimum.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # in-flight events only; the durable copy is the outbox in PostgreSQL (prod: resource group delete lock)
resource "azurerm_servicebus_namespace" "this" {
  name                = "${local.name}-sb-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = "Standard"
  tags                = var.tags

  local_auth_enabled            = false
  minimum_tls_version           = "1.2"
  public_network_access_enabled = true # Standard has no private endpoints; every caller needs an Entra ID role

  # checkov:skip=CKV_AZURE_199:Double encryption with a customer-managed key is Premium-only; Standard encrypts at rest with Microsoft-managed keys.
  # checkov:skip=CKV_AZURE_201:Customer-managed keys are Premium-only; events are transient here (TTL message_ttl) and the durable copies (PostgreSQL, lake) use the stack key.
  # checkov:skip=CKV_AZURE_202:A namespace identity is only used to reach a customer-managed key (Premium); the stack's identities are on the callers.
  # checkov:skip=CKV_AZURE_204:Standard tier has no private endpoints; local auth is disabled, so the public endpoint only accepts Entra ID tokens with a data role.
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # covered by the namespace: resource group delete lock in prod
resource "azurerm_servicebus_topic" "orders" {
  name         = "orders"
  namespace_id = azurerm_servicebus_namespace.this.id

  default_message_ttl = var.message_ttl

  # The relay sets MessageId = event ID: a resend after a relay crash inside this window is dropped by the
  # broker. Consumers still deduplicate, because a resend can arrive after the window.
  requires_duplicate_detection            = true
  duplicate_detection_history_time_window = var.duplicate_detection_window

  partitioning_enabled = false
}

resource "azurerm_servicebus_subscription" "consumer" {
  for_each = local.consumers

  name     = each.key
  topic_id = azurerm_servicebus_topic.orders.id

  max_delivery_count  = var.max_delivery_count
  lock_duration       = "PT1M"
  default_message_ttl = var.message_ttl

  # Nothing is dropped silently: expired messages and filter errors are dead-lettered, and the dead letters
  # are forwarded to a queue of their own so each consumer's failures can be counted and alerted on.
  dead_lettering_on_message_expiration      = true
  dead_lettering_on_filter_evaluation_error = true
  forward_dead_lettered_messages_to         = azurerm_servicebus_queue.dead_letters[each.key].name

  # Per-order ordering: set requires_session = true and the relay's SessionId = order ID (see README).
  requires_session = false
}

# Filter at the bus: a consumer that only handles one event type never gets invoked for the others.
# Naming the rule "$Default" replaces the catch-all rule Service Bus creates with every subscription.
resource "azurerm_servicebus_subscription_rule" "by_type" {
  for_each = { for k, c in local.consumers : k => c if c.filter != null }

  name            = "$Default"
  subscription_id = azurerm_servicebus_subscription.consumer[each.key].id
  filter_type     = "CorrelationFilter"

  correlation_filter {
    label = each.value.filter # the relay sets Subject (label) = event type
  }
}

# One dead-letter queue per consumer. Kept until someone looks at them: no TTL.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # covered by the namespace: resource group delete lock in prod
resource "azurerm_servicebus_queue" "dead_letters" {
  for_each = local.consumers

  name         = "${each.key}-dlq"
  namespace_id = azurerm_servicebus_namespace.this.id

  max_delivery_count                   = var.max_delivery_count
  dead_lettering_on_message_expiration = false
  partitioning_enabled                 = false
}
