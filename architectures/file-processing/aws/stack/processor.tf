locals {
  processor_timeout = 60 # seconds; long documents are asynchronous Textract jobs, never a wait in here
}

data "archive_file" "processor" {
  type        = "zip"
  source_file = "${path.module}/../src/processor.py"
  output_path = "${path.module}/.build/processor.zip"
}

resource "aws_cloudwatch_log_group" "processor" {
  name              = "/aws/lambda/${local.name}-processor"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.stack.arn
  # checkov:skip=CKV_AWS_338:Retention is set per environment (log_retention_days); keep a year where audit rules require it.
}

resource "aws_lambda_function" "processor" {
  function_name = "${local.name}-processor"
  role          = aws_iam_role.processor.arn
  runtime       = "python3.13"
  architectures = ["arm64"]
  handler       = "processor.handler"
  memory_size   = var.processor_memory_mb
  timeout       = local.processor_timeout

  filename         = data.archive_file.processor.output_path
  source_code_hash = data.archive_file.processor.output_base64sha256

  # Fuse for Textract's per-second quotas and the bill; the queue absorbs whatever waits.
  reserved_concurrent_executions = var.processor_max_concurrency

  environment {
    variables = {
      BUCKET_NAME        = aws_s3_bucket.uploads.id
      TABLE_NAME         = aws_dynamodb_table.files.name
      TEXTRACT_TOPIC_ARN = aws_sns_topic.textract.arn
      TEXTRACT_ROLE_ARN  = aws_iam_role.textract.arn
      MAX_TEXT_CHARS     = tostring(var.max_text_chars)
    }
  }

  logging_config {
    log_format = "JSON"
    log_group  = aws_cloudwatch_log_group.processor.name
  }

  tracing_config {
    mode = "Active"
  }

  # checkov:skip=CKV_AWS_117:Talks only to AWS APIs; a VPC would need NAT or five interface endpoints for nothing in return.
  # checkov:skip=CKV_AWS_116:Fed by SQS: failed messages go to the queue's dead-letter queue (events.tf), a function DLQ only applies to asynchronous invocations.
  # checkov:skip=CKV_AWS_173:Environment holds only resource names and ARNs, no secrets; AWS-managed encryption applies.
  # checkov:skip=CKV_AWS_272:Code signing needs a signing profile per organisation; enable it when you adopt AWS Signer.
}

resource "aws_lambda_event_source_mapping" "processor" {
  event_source_arn        = aws_sqs_queue.processor.arn
  function_name           = aws_lambda_function.processor.arn
  batch_size              = 5
  function_response_types = ["ReportBatchItemFailures"] # retry only the messages that failed

  scaling_config {
    maximum_concurrency = max(2, var.processor_max_concurrency) # SQS pollers stop before the function throttles
  }
}
