# Four small functions packaged from src/: the orders service, the outbox relay and the two consumers.
# Each has its own role (iam.tf), log group and concurrency cap.

data "archive_file" "src" {
  type        = "zip"
  source_dir  = "${path.module}/../src"
  output_path = "${path.module}/.build/src.zip"
  excludes    = ["__pycache__"]
}

locals {
  data_api_env = {
    CLUSTER_ARN = aws_rds_cluster.main.arn
    DB_NAME     = local.db_name
  }

  functions = {
    orders = {
      description = "Writes an order and its outbox event in one transaction"
      timeout     = 10
      memory      = 256
      concurrency = var.orders_reserved_concurrency
      env         = merge(local.data_api_env, { SECRET_ARN = aws_secretsmanager_secret.db_role["orders"].arn })
    }
    relay = {
      description = "Publishes unsent outbox rows to the event bus"
      timeout     = var.relay_poll_seconds + 60 # room to wake a paused database (dev) and drain
      memory      = 256
      concurrency = 1 # one relay at a time keeps publication in outbox order
      env = merge(local.data_api_env, {
        SECRET_ARN     = aws_secretsmanager_secret.db_role["relay"].arn
        EVENT_BUS_NAME = aws_cloudwatch_event_bus.main.name
        EVENT_SOURCE   = local.event_source
        POLL_SECONDS   = tostring(var.relay_poll_seconds)
      })
    }
    billing = {
      description = "Records one charge per order.created event"
      timeout     = local.consumer_timeout
      memory      = 256
      concurrency = var.consumer_max_concurrency
      env = {
        TABLE_NAME         = aws_dynamodb_table.consumer["billing"].name
        SUPPORTED_VERSIONS = join(",", local.subscriptions.billing.versions)
      }
    }
    notifications = {
      description = "Sends one e-mail per order.created event"
      timeout     = local.consumer_timeout
      memory      = 256
      concurrency = var.consumer_max_concurrency
      env = {
        TABLE_NAME         = aws_dynamodb_table.consumer["notifications"].name
        SUPPORTED_VERSIONS = join(",", local.subscriptions.notifications.versions)
        SENDER             = coalesce(var.notification_email, "-") # "-" logs instead of sending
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

  # checkov:skip=CKV_AWS_117:The functions reach the database through the RDS Data API and everything else through AWS APIs; a VPC would add NAT or endpoints for nothing.
  # checkov:skip=CKV_AWS_116:Consumers get their DLQ on the SQS queue (redrive policy); the relay is idempotent and simply runs again on the next schedule; orders is invoked synchronously.
  # checkov:skip=CKV_AWS_173:Environment holds only ARNs and names, no secrets; AWS-managed encryption applies.
  # checkov:skip=CKV_AWS_272:Code signing needs a signing profile per organisation; enable it when you adopt AWS Signer.
}

# --- relay schedule ---------------------------------------------------------------------

# A run that could not start in time is dropped: the next one picks up the same rows.
resource "aws_lambda_function_event_invoke_config" "relay" {
  function_name                = aws_lambda_function.fn["relay"].function_name
  maximum_event_age_in_seconds = 60
  maximum_retry_attempts       = 0
}

resource "aws_scheduler_schedule" "relay" {
  name                = "${local.name}-relay"
  description         = "Starts the outbox relay"
  schedule_expression = var.relay_schedule
  kms_key_arn         = aws_kms_key.stack.arn

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_lambda_function.fn["relay"].arn
    role_arn = aws_iam_role.scheduler.arn

    retry_policy {
      maximum_retry_attempts = 0 # the next tick is the retry
    }
  }
}
