# Alerts go to one encrypted topic: subscribe e-mail (alarm_email) or your paging tool to it.
resource "aws_sns_topic" "alerts" {
  name              = "${local.name}-file-processing-alerts"
  kms_master_key_id = aws_kms_key.stack.arn
}

resource "aws_sns_topic_subscription" "alerts_email" {
  count     = var.alarm_email != null ? 1 : 0
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alarm_email
}

data "aws_iam_policy_document" "alerts" {
  statement {
    sid       = "EventBridgeRules"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [aws_cloudwatch_event_rule.malware_found.arn, aws_cloudwatch_event_rule.scanner_health.arn]
    }
  }

  statement {
    sid       = "CloudWatchAlarms"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]
    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn    = aws_sns_topic.alerts.arn
  policy = data.aws_iam_policy_document.alerts.json
}

# Security: every infected upload is worth a look (who uploaded it, from where).
resource "aws_cloudwatch_event_rule" "malware_found" {
  name        = "${local.name}-malware-found"
  description = "Infected uploads in ${aws_s3_bucket.uploads.id}"
  event_pattern = jsonencode({
    source        = ["aws.guardduty"]
    "detail-type" = ["GuardDuty Malware Protection Object Scan Result"]
    detail = {
      s3ObjectDetails   = { bucketName = [aws_s3_bucket.uploads.id] }
      scanResultDetails = { scanResultStatus = ["THREATS_FOUND"] }
    }
  })
}

# Operations: if GuardDuty cannot tag or loses access to the bucket, the gate stays shut and nothing is processed.
resource "aws_cloudwatch_event_rule" "scanner_health" {
  name        = "${local.name}-scanner-health"
  description = "GuardDuty Malware Protection problems on ${aws_s3_bucket.uploads.id}"
  event_pattern = jsonencode({
    source = ["aws.guardduty"]
    "detail-type" = [
      "GuardDuty Malware Protection Post Scan Action Failed",
      "GuardDuty Malware Protection Resource Status Warning",
      "GuardDuty Malware Protection Resource Status Error",
    ]
  })
}

resource "aws_cloudwatch_event_target" "alerts" {
  for_each = {
    malware = aws_cloudwatch_event_rule.malware_found.name
    scanner = aws_cloudwatch_event_rule.scanner_health.name
  }

  rule      = each.value
  target_id = "alerts-topic"
  arn       = aws_sns_topic.alerts.arn
}

locals {
  alarms = {
    dead-letters = {
      description = "Messages the processor gave up on (5 attempts). Inspect, fix, redrive."
      namespace   = "AWS/SQS"
      metric      = "ApproximateNumberOfMessagesVisible"
      dimensions  = { QueueName = aws_sqs_queue.processor_dlq.name }
      statistic   = "Maximum"
      threshold   = 0
    }
    queue-age = {
      description = "Scan results waiting too long: processor throttled, failing or Textract quota reached."
      namespace   = "AWS/SQS"
      metric      = "ApproximateAgeOfOldestMessage"
      dimensions  = { QueueName = aws_sqs_queue.processor.name }
      statistic   = "Maximum"
      threshold   = var.queue_age_alarm_seconds
    }
    processor-errors = {
      description = "Processor invocations failing."
      namespace   = "AWS/Lambda"
      metric      = "Errors"
      dimensions  = { FunctionName = aws_lambda_function.processor.function_name }
      statistic   = "Sum"
      threshold   = 0
    }
    api-errors = {
      description = "Upload API answering 5xx."
      namespace   = "AWS/ApiGateway"
      metric      = "5xx"
      dimensions  = { ApiId = aws_apigatewayv2_api.http.id, Stage = "$default" }
      statistic   = "Sum"
      threshold   = 0
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "this" {
  for_each = local.alarms

  alarm_name          = "${local.name}-${each.key}"
  alarm_description   = each.value.description
  namespace           = each.value.namespace
  metric_name         = each.value.metric
  dimensions          = each.value.dimensions
  statistic           = each.value.statistic
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanThreshold"
  threshold           = each.value.threshold
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}
