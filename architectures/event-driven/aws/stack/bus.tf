# The custom event bus, its archive for replay, the schema registry and one rule per consumer.
locals {
  # What each Lambda consumer subscribes to. A consumer lists the schema versions it understands: when the
  # orders service starts publishing version 2 next to version 1, each consumer moves when it is ready.
  subscriptions = {
    billing       = { types = ["order.created"], versions = [1] }
    notifications = { types = ["order.created"], versions = [1] }
  }
}

resource "aws_cloudwatch_event_bus" "main" {
  name               = "${local.name}-events"
  description        = "Business events published by the ${local.name} outbox relay"
  kms_key_identifier = aws_kms_key.stack.arn
}

# Every event published on the bus, kept for replay: bootstrap a new consumer or reprocess a broken one.
resource "aws_cloudwatch_event_archive" "main" {
  name               = "${local.name}-events"
  description        = "All events from ${local.event_source}"
  event_source_arn   = aws_cloudwatch_event_bus.main.arn
  retention_days     = var.archive_retention_days
  kms_key_identifier = aws_kms_key.stack.arn
  event_pattern      = jsonencode({ source = [local.event_source] })
}

# --- schema registry -------------------------------------------------------------
# A custom registry costs nothing. The schema documents the contract and generates code bindings;
# EventBridge does not validate events against it, so the relay publishes only what the outbox holds.

resource "aws_schemas_registry" "events" {
  name        = "${local.name}-events"
  description = "Contracts of the events on ${aws_cloudwatch_event_bus.main.name}"
}

resource "aws_schemas_schema" "order_created_v1" {
  name          = "${local.event_source}@order.created.v1"
  registry_name = aws_schemas_registry.events.name
  type          = "JSONSchemaDraft4"
  description   = "order.created, version 1 (the EventBridge detail)"
  content       = file("${path.module}/schemas/order-created.v1.json")
}

# --- routing -----------------------------------------------------------------------

resource "aws_cloudwatch_event_rule" "consumer" {
  for_each = local.subscriptions

  name           = "${local.name}-${each.key}"
  description    = "Events the ${each.key} consumer handles"
  event_bus_name = aws_cloudwatch_event_bus.main.name
  event_pattern = jsonencode({
    source        = [local.event_source]
    "detail-type" = each.value.types
    detail        = { version = each.value.versions }
  })
}

# Each consumer gets its own queue: a slow or failing consumer only grows its own backlog.
resource "aws_cloudwatch_event_target" "consumer" {
  for_each = local.subscriptions

  event_bus_name = aws_cloudwatch_event_bus.main.name
  rule           = aws_cloudwatch_event_rule.consumer[each.key].name
  target_id      = "${each.key}-queue"
  arn            = aws_sqs_queue.consumer[each.key].arn

  retry_policy {
    maximum_event_age_in_seconds = 86400
    maximum_retry_attempts       = 185
  }

  # Events EventBridge could not deliver to the queue land in the consumer's own DLQ too.
  dead_letter_config {
    arn = aws_sqs_queue.dlq[each.key].arn
  }
}
