# Two small functions packaged from src/: the receiver (behind the HTTP API) and the processor (fed by SQS).
# Each has its own role (iam.tf), log group and concurrency cap.

data "archive_file" "src" {
  type        = "zip"
  source_dir  = "${path.module}/../src"
  output_path = "${path.module}/.build/src.zip"
  excludes    = ["__pycache__"]
}

locals {
  functions = {
    receiver = {
      description = "Verifies webhook signatures, stores the raw event and enqueues it"
      timeout     = 10
      memory      = var.receiver_memory_mb
      concurrency = var.receiver_reserved_concurrency
      env = {
        TABLE_NAME                  = aws_dynamodb_table.inbox.name
        QUEUE_URL                   = aws_sqs_queue.events.url
        SIGNING_SECRET_ARNS         = jsonencode({ for p in var.webhook_providers : p => aws_secretsmanager_secret.signing[p].arn })
        SIGNATURE_TOLERANCE_SECONDS = tostring(var.signature_tolerance_seconds)
        INBOX_RETENTION_DAYS        = tostring(var.inbox_retention_days)
        MAX_BODY_BYTES              = "262144"
      }
    }
    processor = {
      description = "Applies each event once and forwards it to the third-party API"
      timeout     = local.processor_timeout
      memory      = 256
      concurrency = var.processor_max_concurrency
      env = {
        TABLE_NAME                = aws_dynamodb_table.inbox.name
        TARGET_URL                = var.target_url == null ? "" : var.target_url # empty: the processor only logs
        TARGET_TIMEOUT_SECONDS    = tostring(var.target_timeout_seconds)
        TARGET_MAX_ATTEMPTS       = "3"
        BREAKER_FAILURE_THRESHOLD = "5"
        BREAKER_COOLDOWN_SECONDS  = "60"
      }
    }
  }
}

resource "aws_cloudwatch_log_group" "fn" {
  for_each = local.functions

  name              = "/aws/lambda/${local.name}-${each.key}"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.stack.arn
  # checkov:skip=CKV_AWS_338:Retention is set per environment (log_retention_days); keep a year where audit rules require it.
}

resource "aws_lambda_function" "fn" {
  for_each = local.functions

  function_name = "${local.name}-${each.key}"
  description   = each.value.description
  role          = aws_iam_role.fn[each.key].arn
  runtime       = "python3.13"
  architectures = ["arm64"]
  handler       = "${each.key}.handler"
  memory_size   = each.value.memory
  timeout       = each.value.timeout

  filename         = data.archive_file.src.output_path
  source_code_hash = data.archive_file.src.output_base64sha256

  reserved_concurrent_executions = each.value.concurrency

  environment {
    variables = each.value.env
  }

  logging_config {
    log_format = "JSON"
    log_group  = aws_cloudwatch_log_group.fn[each.key].name
  }

  tracing_config {
    mode = "Active"
  }

  depends_on = [aws_iam_role_policy.fn]

  # checkov:skip=CKV_AWS_117:The functions only call AWS APIs and the third party over HTTPS; a VPC would add a NAT Gateway for nothing unless the third party requires a fixed IP (see README).
  # checkov:skip=CKV_AWS_116:The receiver is invoked synchronously (errors go back to the provider, which retries); the processor's DLQ is on the SQS queue (redrive policy).
  # checkov:skip=CKV_AWS_173:Environment holds only names, ARNs and tuning values; the signing secrets are read at runtime from Secrets Manager.
  # checkov:skip=CKV_AWS_272:Code signing needs a signing profile per organisation; enable it when you adopt AWS Signer.
}

# Batches cut invocations; only failed messages go back to the queue; maximum concurrency is the pace at
# which the third party is called (reserved concurrency matches it, so Lambda never throttles messages back).
resource "aws_lambda_event_source_mapping" "processor" {
  event_source_arn                   = aws_sqs_queue.events.arn
  function_name                      = aws_lambda_function.fn["processor"].arn
  batch_size                         = 10
  maximum_batching_window_in_seconds = 5
  function_response_types            = ["ReportBatchItemFailures"]

  scaling_config {
    maximum_concurrency = var.processor_max_concurrency
  }
}
