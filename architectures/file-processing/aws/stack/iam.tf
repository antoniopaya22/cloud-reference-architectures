# Each component has its own role with only what it uses. Every role carries the CI permissions boundary.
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
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

# ── API: signs uploads into incoming/ and keeps the status records. It cannot read any file. ──
resource "aws_iam_role" "api_fn" {
  name                 = "${local.name}-api-fn"
  assume_role_policy   = data.aws_iam_policy_document.lambda_assume.json
  permissions_boundary = var.permissions_boundary_arn
}

data "aws_iam_policy_document" "api_fn" {
  # A presigned POST carries the signer's permissions: this is all an upload URL can ever do.
  statement {
    sid       = "PutUploadsOnly"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.uploads.arn}/${local.upload_prefix}*"]
  }

  statement {
    sid       = "EncryptUploadsAndRecords"
    actions   = ["kms:GenerateDataKey", "kms:Decrypt"]
    resources = [aws_kms_key.stack.arn]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values = [
        "s3.${data.aws_region.current.region}.amazonaws.com",
        "dynamodb.${data.aws_region.current.region}.amazonaws.com",
      ]
    }
  }

  statement {
    sid       = "FilesTable"
    actions   = ["dynamodb:PutItem", "dynamodb:GetItem"]
    resources = [aws_dynamodb_table.files.arn]
  }

  statement {
    sid       = "Logs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.api_fn.arn}:*"]
  }

  statement {
    sid       = "Tracing"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
    resources = ["*"] # X-Ray does not support resource-level permissions
  }
}

resource "aws_iam_role_policy" "api_fn" {
  name   = "runtime"
  role   = aws_iam_role.api_fn.id
  policy = data.aws_iam_policy_document.api_fn.json
}

# ── Processor: reads uploads (the bucket policy still requires the clean tag), runs Textract, writes results. ──
resource "aws_iam_role" "processor" {
  name                 = "${local.name}-processor"
  assume_role_policy   = data.aws_iam_policy_document.lambda_assume.json
  permissions_boundary = var.permissions_boundary_arn
}

data "aws_iam_policy_document" "processor" {
  statement {
    sid       = "ReadUploads"
    actions   = ["s3:GetObject", "s3:GetObjectVersion"]
    resources = ["${aws_s3_bucket.uploads.arn}/${local.upload_prefix}*"]
  }

  statement {
    sid       = "DecryptUploadsQueueAndRecords"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = [aws_kms_key.stack.arn]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values = [
        "s3.${data.aws_region.current.region}.amazonaws.com",
        "sqs.${data.aws_region.current.region}.amazonaws.com",
        "dynamodb.${data.aws_region.current.region}.amazonaws.com",
      ]
    }
  }

  statement {
    sid = "TextDetection"
    actions = [
      "textract:DetectDocumentText",
      "textract:StartDocumentTextDetection",
      "textract:GetDocumentTextDetection",
    ]
    resources = ["*"] # Textract has no resource-level permissions for these actions
  }

  statement {
    sid       = "LetTextractNotify"
    actions   = ["iam:PassRole"]
    resources = [aws_iam_role.textract.arn]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["textract.amazonaws.com"]
    }
  }

  statement {
    sid       = "FilesTable"
    actions   = ["dynamodb:UpdateItem"]
    resources = [aws_dynamodb_table.files.arn]
  }

  statement {
    sid       = "ConsumeQueue"
    actions   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:ChangeMessageVisibility", "sqs:GetQueueAttributes"]
    resources = [aws_sqs_queue.processor.arn]
  }

  statement {
    sid       = "Logs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.processor.arn}:*"]
  }

  statement {
    sid       = "Tracing"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
    resources = ["*"] # X-Ray does not support resource-level permissions
  }
}

resource "aws_iam_role_policy" "processor" {
  name   = "runtime"
  role   = aws_iam_role.processor.id
  policy = data.aws_iam_policy_document.processor.json
}

# ── Textract: publishes job completions to the stack's topic, nothing else. ──
data "aws_iam_policy_document" "textract_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["textract.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_iam_role" "textract" {
  name                 = "${local.name}-textract-notify"
  assume_role_policy   = data.aws_iam_policy_document.textract_assume.json
  permissions_boundary = var.permissions_boundary_arn
}

data "aws_iam_policy_document" "textract" {
  statement {
    sid       = "PublishCompletions"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.textract.arn]
  }

  statement {
    sid       = "EncryptedTopic"
    actions   = ["kms:GenerateDataKey", "kms:Decrypt"]
    resources = [aws_kms_key.stack.arn]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["sns.${data.aws_region.current.region}.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "textract" {
  name   = "publish-completions"
  role   = aws_iam_role.textract.id
  policy = data.aws_iam_policy_document.textract.json
}
