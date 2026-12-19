# A standard queue between the receiver and the processor, and its dead-letter queue. Messages are references
# to inbox items ({"provider", "event_id"}), never the payload. Standard, not FIFO: FIFO deduplicates for only
# five minutes and the processor has to be idempotent anyway.

resource "aws_sqs_queue" "dlq" {
  name                              = "${local.name}-events-dlq"
  message_retention_seconds         = 1209600 # 14 days, the maximum: time to fix the cause and redrive
  kms_master_key_id                 = aws_kms_key.stack.arn
  kms_data_key_reuse_period_seconds = 300
}

resource "aws_sqs_queue" "events" {
  name                              = "${local.name}-events"
  visibility_timeout_seconds        = 6 * local.processor_timeout
  message_retention_seconds         = 345600 # 4 days of backlog while the third party is down
  receive_wait_time_seconds         = 20
  kms_master_key_id                 = aws_kms_key.stack.arn
  kms_data_key_reuse_period_seconds = 300

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.max_receive_count
  })
}

resource "aws_sqs_queue_redrive_allow_policy" "dlq" {
  queue_url = aws_sqs_queue.dlq.id
  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue"
    sourceQueueArns   = [aws_sqs_queue.events.arn]
  })
}

# Access comes from the function roles (iam.tf); the queue policies only refuse plain HTTP.
data "aws_iam_policy_document" "queue" {
  statement {
    sid       = "DenyPlainHttp"
    effect    = "Deny"
    actions   = ["sqs:*"]
    resources = [aws_sqs_queue.events.arn, aws_sqs_queue.dlq.arn]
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

resource "aws_sqs_queue_policy" "events" {
  queue_url = aws_sqs_queue.events.id
  policy    = data.aws_iam_policy_document.queue.json
}

resource "aws_sqs_queue_policy" "dlq" {
  queue_url = aws_sqs_queue.dlq.id
  policy    = data.aws_iam_policy_document.queue.json
}
