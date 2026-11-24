data "archive_file" "api" {
  type        = "zip"
  source_dir  = "${path.module}/../src"
  output_path = "${path.module}/.build/api.zip"
  excludes    = ["__pycache__"]
}

resource "aws_cloudwatch_log_group" "api_fn" {
  name              = "/aws/lambda/${local.name}-api"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.stack.arn
  # checkov:skip=CKV_AWS_338:Retention is set per environment (log_retention_days); keep a year where audit rules require it.
}

resource "aws_lambda_function" "api" {
  function_name = "${local.name}-api"
  role          = aws_iam_role.api_fn.arn
  runtime       = "python3.13"
  architectures = ["arm64"]
  handler       = "handler.handler"
  memory_size   = var.lambda_memory_mb
  timeout       = 10

  filename         = data.archive_file.api.output_path
  source_code_hash = data.archive_file.api.output_base64sha256

  reserved_concurrent_executions = var.lambda_reserved_concurrency

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.items.name
    }
  }

  logging_config {
    log_format = "JSON"
    log_group  = aws_cloudwatch_log_group.api_fn.name
  }

  tracing_config {
    mode = "Active"
  }

  # checkov:skip=CKV_AWS_117:Serverless API with no private dependencies; a VPC would add NAT cost and cold-start latency.
  # checkov:skip=CKV_AWS_116:Synchronous invocation from API Gateway; errors go back to the caller, a DLQ would never receive them.
  # checkov:skip=CKV_AWS_173:Environment holds only the table name, no secrets; AWS-managed encryption applies.
  # checkov:skip=CKV_AWS_272:Code signing needs a signing profile per organisation; enable it when you adopt AWS Signer.
}
