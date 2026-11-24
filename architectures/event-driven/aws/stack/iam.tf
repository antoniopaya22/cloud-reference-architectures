# One role per function, each with only what that function uses, on this stack's resources only.

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "fn" {
  for_each = local.functions

  name                 = "${local.name}-${each.key}-fn"
  assume_role_policy   = data.aws_iam_policy_document.lambda_assume.json
  permissions_boundary = var.permissions_boundary_arn
}

resource "aws_iam_role_policy" "fn" {
  for_each = local.functions

  name = "runtime"
  role = aws_iam_role.fn[each.key].id
  policy = {
    orders        = data.aws_iam_policy_document.orders.json
    relay         = data.aws_iam_policy_document.relay.json
    billing       = data.aws_iam_policy_document.consumer["billing"].json
    notifications = data.aws_iam_policy_document.consumer["notifications"].json
  }[each.key]
}

locals {
  data_api_actions = [
    "rds-data:BeginTransaction",
    "rds-data:CommitTransaction",
    "rds-data:ExecuteStatement",
    "rds-data:RollbackTransaction",
  ]
}

# --- orders: insert through the Data API with its own database login ----------------

data "aws_iam_policy_document" "orders" {
  statement {
    sid       = "DataApi"
    actions   = local.data_api_actions
    resources = [aws_rds_cluster.main.arn]
  }

  statement {
    sid       = "OwnDatabaseLogin"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.db_role["orders"].arn]
  }

  statement {
    sid       = "SecretKey"
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.stack.arn]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["secretsmanager.${local.region}.amazonaws.com"]
    }
  }

  statement {
    sid       = "Logs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.fn["orders"].arn}:*"]
  }

  statement {
    sid       = "Tracing"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
    resources = ["*"] # X-Ray does not support resource-level permissions
  }
}

# --- relay: read the outbox, publish to this bus only ----------------------------------

data "aws_iam_policy_document" "relay" {
  statement {
    sid       = "DataApi"
    actions   = local.data_api_actions
    resources = [aws_rds_cluster.main.arn]
  }

  statement {
    sid       = "OwnDatabaseLogin"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.db_role["relay"].arn]
  }

  statement {
    sid       = "PublishToThisBus"
    actions   = ["events:PutEvents"]
    resources = [aws_cloudwatch_event_bus.main.arn]
    condition {
      test     = "StringEquals"
      variable = "events:source"
      values   = [local.event_source]
    }
  }

  statement {
    sid       = "SecretAndBusKey"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = [aws_kms_key.stack.arn]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["secretsmanager.${local.region}.amazonaws.com", "events.${local.region}.amazonaws.com"]
    }
  }

  statement {
    sid       = "Logs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.fn["relay"].arn}:*"]
  }

  statement {
    sid       = "Tracing"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
    resources = ["*"] # X-Ray does not support resource-level permissions
  }
}

# --- consumers: their own queue and their own table, nothing else -----------------------

data "aws_iam_policy_document" "consumer" {
  for_each = local.consumers

  statement {
    sid       = "OwnQueue"
    actions   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes", "sqs:ChangeMessageVisibility"]
    resources = [aws_sqs_queue.consumer[each.key].arn]
  }

  statement {
    sid = "OwnTable"
    # billing only ever adds charges; notifications removes its marker when sending fails.
    actions   = each.key == "billing" ? ["dynamodb:PutItem"] : ["dynamodb:PutItem", "dynamodb:DeleteItem"]
    resources = [aws_dynamodb_table.consumer[each.key].arn]
  }

  statement {
    sid       = "QueueAndTableKey"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = [aws_kms_key.stack.arn]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["sqs.${local.region}.amazonaws.com", "dynamodb.${local.region}.amazonaws.com"]
    }
  }

  dynamic "statement" {
    for_each = each.key == "notifications" && var.notification_email != null ? [1] : []
    content {
      sid       = "SendFromItsIdentityOnly"
      actions   = ["ses:SendEmail"]
      resources = [aws_sesv2_email_identity.notifications[0].arn]
      condition {
        test     = "StringEquals"
        variable = "ses:FromAddress"
        values   = [var.notification_email]
      }
    }
  }

  statement {
    sid       = "Logs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.fn[each.key].arn}:*"]
  }

  statement {
    sid       = "Tracing"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
    resources = ["*"] # X-Ray does not support resource-level permissions
  }
}

# --- scheduler: may start the relay and nothing else ------------------------------------

data "aws_iam_policy_document" "scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  name                 = "${local.name}-relay-scheduler"
  assume_role_policy   = data.aws_iam_policy_document.scheduler_assume.json
  permissions_boundary = var.permissions_boundary_arn
}

data "aws_iam_policy_document" "scheduler" {
  statement {
    sid       = "StartRelay"
    actions   = ["lambda:InvokeFunction"]
    resources = [aws_lambda_function.fn["relay"].arn]
  }

  # The schedule is encrypted with the stack key; Scheduler decrypts it with this role.
  statement {
    sid       = "ScheduleKey"
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.stack.arn]
  }
}

resource "aws_iam_role_policy" "scheduler" {
  name   = "invoke-relay"
  role   = aws_iam_role.scheduler.id
  policy = data.aws_iam_policy_document.scheduler.json
}
