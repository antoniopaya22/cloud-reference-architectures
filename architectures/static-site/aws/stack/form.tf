# The contact form: a Lambda function behind CloudFront on /api/*. Its URL requires SigV4 (AWS_IAM), and
# only this distribution can sign for it (OAC + the two permissions below), so the URL is useless on its own.

data "archive_file" "form" {
  type        = "zip"
  source_dir  = "${path.module}/../src"
  output_path = "${path.module}/.build/form.zip"
  excludes    = ["__pycache__"]
}

resource "aws_cloudwatch_log_group" "form" {
  name              = "/aws/lambda/${local.name}-form"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.stack.arn
  # checkov:skip=CKV_AWS_338:Retention is set per environment (log_retention_days); keep a year where audit rules require it.
}

resource "aws_lambda_function" "form" {
  function_name = "${local.name}-form"
  description   = "Contact form of the ${local.name} static site"
  role          = aws_iam_role.form.arn
  runtime       = "python3.13"
  architectures = ["arm64"]
  handler       = "handler.handler"
  memory_size   = var.lambda_memory_mb
  timeout       = 10

  filename         = data.archive_file.form.output_path
  source_code_hash = data.archive_file.form.output_base64sha256

  # A spam wave cannot scale the function (or the bill) past this.
  reserved_concurrent_executions = var.lambda_reserved_concurrency

  # Names only: the HMAC key is read from Secrets Manager at runtime.
  environment {
    variables = {
      SUBMISSIONS_BUCKET   = aws_s3_bucket.submissions.bucket
      HMAC_SECRET_ARN      = aws_secretsmanager_secret.hmac.arn
      CHALLENGE_MAX_NUMBER = tostring(var.challenge_max_number)
      ALLOWED_ORIGINS      = join(",", local.allowed_origins)
    }
  }

  logging_config {
    log_format = "JSON"
    log_group  = aws_cloudwatch_log_group.form.name
  }

  tracing_config {
    mode = "Active"
  }

  # checkov:skip=CKV_AWS_117:The function only calls AWS APIs; a VPC would add NAT or endpoints and cold-start latency for nothing.
  # checkov:skip=CKV_AWS_116:Synchronous invocation through CloudFront; errors go back to the browser, a DLQ would never receive them.
  # checkov:skip=CKV_AWS_173:Environment holds only resource names, no secrets; AWS-managed encryption applies.
  # checkov:skip=CKV_AWS_272:Code signing needs a signing profile per organisation; enable it when you adopt AWS Signer.
}

resource "aws_lambda_function_url" "form" {
  function_name      = aws_lambda_function.form.function_name
  authorization_type = "AWS_IAM"
}

# CloudFront's OAC signs the request; both permissions are needed for a function URL, each limited to
# this distribution.
resource "aws_lambda_permission" "cloudfront_url" {
  statement_id           = "AllowCloudFrontInvokeFunctionUrl"
  action                 = "lambda:InvokeFunctionUrl"
  function_name          = aws_lambda_function.form.function_name
  principal              = "cloudfront.amazonaws.com"
  source_arn             = aws_cloudfront_distribution.site.arn
  function_url_auth_type = "AWS_IAM"
}

resource "aws_lambda_permission" "cloudfront_invoke" {
  statement_id             = "AllowCloudFrontInvokeFunction"
  action                   = "lambda:InvokeFunction"
  function_name            = aws_lambda_function.form.function_name
  principal                = "cloudfront.amazonaws.com"
  source_arn               = aws_cloudfront_distribution.site.arn
  invoked_via_function_url = true
}

# --- the one secret ---------------------------------------------------------------
# HMAC key that signs the bot-check challenges. Generated without touching the state: ephemeral value +
# write-only argument. Bump hmac_secret_version to rotate it.
ephemeral "random_password" "hmac" {
  length  = 64
  special = false
}

resource "aws_secretsmanager_secret" "hmac" {
  name                    = "${local.name}/form/hmac-key"
  description             = "Signs the proof-of-work challenges of the contact form"
  kms_key_id              = aws_kms_key.stack.arn
  recovery_window_in_days = 7

  # checkov:skip=CKV2_AWS_57:Rotated by bumping hmac_secret_version; a rotation Lambda only makes sense with app-specific logic.
}

resource "aws_secretsmanager_secret_version" "hmac" {
  secret_id                = aws_secretsmanager_secret.hmac.id
  secret_string_wo         = ephemeral.random_password.hmac.result
  secret_string_wo_version = var.hmac_secret_version
}

# --- submissions ------------------------------------------------------------------
# One JSON object per accepted form, encrypted with the stack key, expiring after the retention period.
# The function can only create objects (and only new ones: the write is conditional), never read them.
resource "aws_s3_bucket" "submissions" {
  bucket        = "${local.name}-submissions-${local.account_id}"
  force_destroy = var.force_destroy

  # checkov:skip=CKV_AWS_18:Object-level access is recorded by CloudTrail data events when enabled; server access logs would add a second log bucket.
  # checkov:skip=CKV_AWS_144:Submissions expire after a short retention; replicating personal data to another region needs its own justification.
  # checkov:skip=CKV2_AWS_62:Add an event notification (SNS e-mail, a ticketing integration) when someone must act on each submission.
}

resource "aws_s3_bucket_public_access_block" "submissions" {
  bucket = aws_s3_bucket.submissions.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "submissions" {
  bucket = aws_s3_bucket.submissions.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "submissions" {
  bucket = aws_s3_bucket.submissions.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.stack.arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_versioning" "submissions" {
  bucket = aws_s3_bucket.submissions.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "submissions" {
  bucket = aws_s3_bucket.submissions.id

  rule {
    id     = "expire-submissions"
    status = "Enabled"
    filter {}

    expiration {
      days = var.submission_retention_days
    }
    noncurrent_version_expiration {
      noncurrent_days = 1
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }

  depends_on = [aws_s3_bucket_versioning.submissions]
}

data "aws_iam_policy_document" "submissions_bucket" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.submissions.arn, "${aws_s3_bucket.submissions.arn}/*"]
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

resource "aws_s3_bucket_policy" "submissions" {
  bucket = aws_s3_bucket.submissions.id
  policy = data.aws_iam_policy_document.submissions_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.submissions]
}
