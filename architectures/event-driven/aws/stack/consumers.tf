# Billing and notifications: one SQS queue + DLQ, one dedup table and one Lambda per consumer.
# Nothing is shared between them, so one slow or broken consumer never holds the other back.

# --- queues ------------------------------------------------------------------------

resource "aws_sqs_queue" "dlq" {
  for_each = local.consumers

  name                              = "${local.name}-${each.key}-dlq"
  message_retention_seconds         = 1209600 # 14 days, the maximum: time to fix the consumer and redrive
  kms_master_key_id                 = aws_kms_key.stack.arn
  kms_data_key_reuse_period_seconds = 300
}

resource "aws_sqs_queue" "consumer" {
  for_each = local.consumers

  name                              = "${local.name}-${each.key}"
  visibility_timeout_seconds        = 6 * local.consumer_timeout # AWS guidance for Lambda consumers
  message_retention_seconds         = 345600                     # 4 days of backlog
  receive_wait_time_seconds         = 20
  kms_master_key_id                 = aws_kms_key.stack.arn
  kms_data_key_reuse_period_seconds = 300

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq[each.key].arn
    maxReceiveCount     = var.consumer_max_receive_count
  })
}

resource "aws_sqs_queue_redrive_allow_policy" "dlq" {
  for_each = local.consumers

  queue_url = aws_sqs_queue.dlq[each.key].id
  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue"
    sourceQueueArns   = [aws_sqs_queue.consumer[each.key].arn]
  })
}

# Only this consumer's rule may send to its queue and DLQ.
data "aws_iam_policy_document" "queue" {
  for_each = local.consumers

  statement {
    sid       = "FromItsRuleOnly"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.consumer[each.key].arn, aws_sqs_queue.dlq[each.key].arn]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [aws_cloudwatch_event_rule.consumer[each.key].arn]
    }
  }

  statement {
    sid       = "DenyPlainHttp"
    effect    = "Deny"
    actions   = ["sqs:*"]
    resources = [aws_sqs_queue.consumer[each.key].arn, aws_sqs_queue.dlq[each.key].arn]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_sqs_queue_policy" "consumer" {
  for_each = local.consumers

  queue_url = aws_sqs_queue.consumer[each.key].id
  policy    = data.aws_iam_policy_document.queue[each.key].json
}

resource "aws_sqs_queue_policy" "dlq" {
  for_each = local.consumers

  queue_url = aws_sqs_queue.dlq[each.key].id
  policy    = data.aws_iam_policy_document.queue[each.key].json
}

# --- idempotency -------------------------------------------------------------------
# Keyed by the envelope "id" (the outbox event_id), which is the same on every redelivery and every relay
# retry. Never key on the SQS message ID or the EventBridge event ID: a relay retry produces new ones.
# billing: the table is the ledger of charges, so the conditional write *is* the side effect.
# notifications: a marker written before sending, expired by TTL after the redelivery window.

resource "aws_dynamodb_table" "consumer" {
  for_each = local.consumers

  name                        = "${local.name}-${each.key}"
  billing_mode                = "PAY_PER_REQUEST"
  hash_key                    = "event_id"
  deletion_protection_enabled = var.deletion_protection

  attribute {
    name = "event_id"
    type = "S"
  }

  ttl {
    enabled        = each.key == "notifications"
    attribute_name = each.key == "notifications" ? "expires_at" : ""
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled     = true
    kms_key_arn = aws_kms_key.stack.arn
  }
}

# --- Lambda wiring -----------------------------------------------------------------

resource "aws_lambda_event_source_mapping" "consumer" {
  for_each = local.consumers

  event_source_arn                   = aws_sqs_queue.consumer[each.key].arn
  function_name                      = aws_lambda_function.fn[each.key].arn
  batch_size                         = 10
  maximum_batching_window_in_seconds = 5
  function_response_types            = ["ReportBatchItemFailures"] # only failed messages are retried

  scaling_config {
    maximum_concurrency = var.consumer_max_concurrency
  }
}

# --- notifications: e-mail through SES ------------------------------------------------

resource "aws_sesv2_email_identity" "notifications" {
  count = var.notification_email == null ? 0 : 1

  email_identity = var.notification_email
}
