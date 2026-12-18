# Scan results (EventBridge) and Textract completions (SNS) land in one queue in front of the processor:
# retries with backoff, a dead-letter queue, and a concurrency cap that protects Textract's quotas.

resource "aws_sqs_queue" "processor_dlq" {
  name                      = "${local.name}-processor-dlq"
  kms_master_key_id         = aws_kms_key.stack.arn
  message_retention_seconds = 1209600 # 14 days to inspect and redrive
}

resource "aws_sqs_queue" "processor" {
  name                       = "${local.name}-processor"
  kms_master_key_id          = aws_kms_key.stack.arn
  visibility_timeout_seconds = local.processor_timeout * 6 # AWS guidance for Lambda consumers
  message_retention_seconds  = 345600                      # 4 days

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.processor_dlq.arn
    maxReceiveCount     = 5
  })
}

resource "aws_sqs_queue_redrive_allow_policy" "processor_dlq" {
  queue_url = aws_sqs_queue.processor_dlq.id
  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue"
    sourceQueueArns   = [aws_sqs_queue.processor.arn]
  })
}

# The trigger is the verdict, not the upload: only scan results for this bucket reach the processor.
resource "aws_cloudwatch_event_rule" "scan_result" {
  name        = "${local.name}-scan-result"
  description = "GuardDuty Malware Protection verdicts for ${aws_s3_bucket.uploads.id}"
  event_pattern = jsonencode({
    source        = ["aws.guardduty"]
    "detail-type" = ["GuardDuty Malware Protection Object Scan Result"]
    detail = {
      s3ObjectDetails = { bucketName = [aws_s3_bucket.uploads.id] }
    }
  })
}

resource "aws_cloudwatch_event_target" "scan_result" {
  rule      = aws_cloudwatch_event_rule.scan_result.name
  target_id = "processor-queue"
  arn       = aws_sqs_queue.processor.arn
}

# Textract publishes job completions for multi-page documents here; the topic forwards them to the queue.
resource "aws_sns_topic" "textract" {
  name              = "${local.name}-textract-jobs"
  kms_master_key_id = aws_kms_key.stack.arn
}

resource "aws_sns_topic_subscription" "textract_to_queue" {
  topic_arn            = aws_sns_topic.textract.arn
  protocol             = "sqs"
  endpoint             = aws_sqs_queue.processor.arn
  raw_message_delivery = true
}

data "aws_iam_policy_document" "processor_queue" {
  statement {
    sid       = "ScanResultsFromEventBridge"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.processor.arn]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [aws_cloudwatch_event_rule.scan_result.arn]
    }
  }

  statement {
    sid       = "TextractCompletionsFromSns"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.processor.arn]
    principals {
      type        = "Service"
      identifiers = ["sns.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [aws_sns_topic.textract.arn]
    }
  }
}

resource "aws_sqs_queue_policy" "processor" {
  queue_url = aws_sqs_queue.processor.id
  policy    = data.aws_iam_policy_document.processor_queue.json
}
