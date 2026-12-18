data "archive_file" "api" {
  type        = "zip"
  source_file = "${path.module}/../src/api.py"
  output_path = "${path.module}/.build/api.zip"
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
  handler       = "api.handler"
  memory_size   = 256
  timeout       = 10

  filename         = data.archive_file.api.output_path
  source_code_hash = data.archive_file.api.output_base64sha256

  reserved_concurrent_executions = var.api_reserved_concurrency

  environment {
    variables = {
      BUCKET_NAME            = aws_s3_bucket.uploads.id
      TABLE_NAME             = aws_dynamodb_table.files.name
      UPLOAD_PREFIX          = local.upload_prefix
      MAX_UPLOAD_BYTES       = tostring(var.max_upload_mb * 1024 * 1024)
      UPLOAD_URL_TTL_SECONDS = tostring(var.upload_url_ttl_seconds)
      PENDING_EXPIRY_SECONDS = tostring(var.pending_expiry_hours * 3600)
      TENANT_CLAIM           = var.jwt_tenant_claim
    }
  }

  logging_config {
    log_format = "JSON"
    log_group  = aws_cloudwatch_log_group.api_fn.name
  }

  tracing_config {
    mode = "Active"
  }

  # checkov:skip=CKV_AWS_117:Talks only to AWS APIs; a VPC would add NAT cost and cold-start latency.
  # checkov:skip=CKV_AWS_116:Synchronous invocation from API Gateway; errors go back to the caller, a DLQ would never receive them.
  # checkov:skip=CKV_AWS_173:Environment holds only names and limits, no secrets; AWS-managed encryption applies.
  # checkov:skip=CKV_AWS_272:Code signing needs a signing profile per organisation; enable it when you adopt AWS Signer.
}

resource "aws_apigatewayv2_api" "http" {
  name          = "${local.name}-api"
  protocol_type = "HTTP"

  dynamic "cors_configuration" {
    for_each = length(var.cors_allowed_origins) > 0 ? [1] : []
    content {
      allow_origins = var.cors_allowed_origins
      allow_methods = ["GET", "POST"]
      allow_headers = ["content-type", "authorization"]
      max_age       = 3600
    }
  }
}

# With an issuer set, every route requires a valid JWT and the tenant prefix comes from its claims.
resource "aws_apigatewayv2_authorizer" "jwt" {
  count = var.jwt_issuer != null ? 1 : 0

  api_id           = aws_apigatewayv2_api.http.id
  name             = "jwt"
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]

  jwt_configuration {
    issuer   = var.jwt_issuer
    audience = var.jwt_audience
  }
}

resource "aws_apigatewayv2_integration" "api_fn" {
  api_id                 = aws_apigatewayv2_api.http.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.api.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "routes" {
  for_each = toset(["POST /uploads", "GET /uploads/{id}"])

  api_id             = aws_apigatewayv2_api.http.id
  route_key          = each.value
  target             = "integrations/${aws_apigatewayv2_integration.api_fn.id}"
  authorization_type = var.jwt_issuer != null ? "JWT" : "NONE"
  authorizer_id      = var.jwt_issuer != null ? aws_apigatewayv2_authorizer.jwt[0].id : null

  # checkov:skip=CKV_AWS_309:The JWT authorizer is on when jwt_issuer is set (prod); dev may run without it, every caller then shares the "public" tenant.
}

resource "aws_cloudwatch_log_group" "access" {
  name              = "/aws/apigateway/${local.name}-api"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.stack.arn
  # checkov:skip=CKV_AWS_338:Retention is set per environment (log_retention_days); keep a year where audit rules require it.
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.http.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_rate_limit  = var.throttle_rate_limit
    throttling_burst_limit = var.throttle_burst_limit
  }

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.access.arn
    format = jsonencode({
      requestId = "$context.requestId"
      ip        = "$context.identity.sourceIp"
      route     = "$context.routeKey"
      status    = "$context.status"
      latencyMs = "$context.responseLatency"
      error     = "$context.integrationErrorMessage"
      authError = "$context.authorizer.error"
    })
  }
}

resource "aws_lambda_permission" "api_gateway" {
  statement_id  = "AllowInvokeFromHttpApi"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.http.execution_arn}/*/*"
}
