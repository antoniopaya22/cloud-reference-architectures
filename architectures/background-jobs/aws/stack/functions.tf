# Both functions ship from the same small package in src/; each has its own role and handler.
data "archive_file" "app" {
  type        = "zip"
  source_dir  = "${path.module}/../src"
  output_path = "${path.module}/.build/app.zip"
  excludes    = ["__pycache__"]
}

resource "aws_cloudwatch_log_group" "fn" {
  for_each = toset(["producer", "worker"])

  name              = "/aws/lambda/${local.name}-${each.key}"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.stack.arn
  # checkov:skip=CKV_AWS_338:Retention is set per environment (log_retention_days); keep a year where audit rules require it.
}

# --- Producer: POST /jobs records the job and enqueues it; GET /jobs/{id} returns its status -------------

resource "aws_lambda_function" "producer" {
  function_name = "${local.name}-producer"
  role          = aws_iam_role.producer.arn
  runtime       = "python3.13"
  architectures = ["arm64"]
  handler       = "producer.handler"
  memory_size   = 256
  timeout       = 10

  filename         = data.archive_file.app.output_path
  source_code_hash = data.archive_file.app.output_base64sha256

  reserved_concurrent_executions = var.producer_reserved_concurrency

  environment {
    variables = {
      TABLE_NAME      = aws_dynamodb_table.jobs.name
      QUEUE_URL       = aws_sqs_queue.jobs.url
      STATUS_TTL_DAYS = tostring(var.status_retention_days)
    }
  }

  logging_config {
    log_format = "JSON"
    log_group  = aws_cloudwatch_log_group.fn["producer"].name
  }

  tracing_config {
    mode = "Active"
  }

  # checkov:skip=CKV_AWS_117:Only talks to AWS APIs; a VPC would add NAT or endpoint cost for nothing.
  # checkov:skip=CKV_AWS_116:Invoked synchronously through its URL; errors go back to the caller, a DLQ would never receive them.
  # checkov:skip=CKV_AWS_173:Environment holds only resource names, no secrets; AWS-managed encryption applies.
  # checkov:skip=CKV_AWS_272:Code signing needs a signing profile per organisation; enable it when you adopt AWS Signer.
}

# Minimal entry point: an IAM-authenticated function URL (SigV4). Callers need lambda:InvokeFunctionUrl
# and lambda:InvokeFunction on this function. Put API Gateway in front for public clients (serverless-api case).
resource "aws_lambda_function_url" "producer" {
  function_name      = aws_lambda_function.producer.function_name
  authorization_type = "AWS_IAM"
}

# --- Worker: polled by the SQS event source mapping ------------------------------------------------------

resource "aws_lambda_function" "worker" {
  function_name = "${local.name}-worker"
  role          = aws_iam_role.worker.arn
  runtime       = "python3.13"
  architectures = ["arm64"]
  handler       = "worker.handler"
  memory_size   = var.worker_memory_mb
  timeout       = var.worker_timeout_seconds

  filename         = data.archive_file.app.output_path
  source_code_hash = data.archive_file.app.output_base64sha256

  environment {
    variables = {
      TABLE_NAME      = aws_dynamodb_table.jobs.name
      RESULTS_BUCKET  = aws_s3_bucket.results.bucket
      STATUS_TTL_DAYS = tostring(var.status_retention_days)
    }
  }

  logging_config {
    log_format = "JSON"
    log_group  = aws_cloudwatch_log_group.fn["worker"].name
  }

  tracing_config {
    mode = "Active"
  }

  # checkov:skip=CKV_AWS_115:Concurrency is capped by the event source mapping's maximum_concurrency, which throttles at the poller; reserved concurrency would throttle invocations and push messages towards the DLQ.
  # checkov:skip=CKV_AWS_116:Failed messages are retried by SQS and dead-lettered by the queue's redrive policy; a function DLQ only applies to asynchronous invocations.
  # checkov:skip=CKV_AWS_117:Only talks to AWS APIs; a VPC would add NAT or endpoint cost for nothing.
  # checkov:skip=CKV_AWS_173:Environment holds only resource names, no secrets; AWS-managed encryption applies.
  # checkov:skip=CKV_AWS_272:Code signing needs a signing profile per organisation; enable it when you adopt AWS Signer.
}

# Lambda pollers scale with queue depth (up to maximum_concurrency) and stop invoking when it is empty.
resource "aws_lambda_event_source_mapping" "worker" {
  event_source_arn                   = aws_sqs_queue.jobs.arn
  function_name                      = aws_lambda_function.worker.arn
  batch_size                         = var.worker_batch_size
  maximum_batching_window_in_seconds = var.worker_batch_window_seconds
  function_response_types            = ["ReportBatchItemFailures"] # one bad message doesn't retry the whole batch

  scaling_config {
    maximum_concurrency = var.worker_max_concurrency
  }

  metrics_config {
    metrics = ["EventCount"]
  }
}
