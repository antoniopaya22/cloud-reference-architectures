# HTTP API with one route per provider: an unknown provider gets a 404 from API Gateway without invoking
# the function. The routes have no authorizer because providers cannot obtain a JWT or sign with SigV4; the
# receiver authenticates every request with the provider's HMAC signature before storing anything.

resource "aws_apigatewayv2_api" "http" {
  name          = "${local.name}-webhooks"
  protocol_type = "HTTP"
}

resource "aws_apigatewayv2_integration" "receiver" {
  api_id                 = aws_apigatewayv2_api.http.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.fn["receiver"].invoke_arn
  payload_format_version = "2.0"
  timeout_milliseconds   = 10000 # providers usually give up after 10-30 s; the receiver answers in milliseconds
}

resource "aws_apigatewayv2_route" "provider" {
  for_each = var.webhook_providers

  api_id    = aws_apigatewayv2_api.http.id
  route_key = "POST /webhooks/${each.key}"
  target    = "integrations/${aws_apigatewayv2_integration.receiver.id}"

  # checkov:skip=CKV_AWS_309:Webhook providers cannot present a JWT or SigV4; every request is authenticated by its HMAC signature in the receiver.
}

resource "aws_cloudwatch_log_group" "access" {
  name              = "/aws/apigateway/${local.name}-webhooks"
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

  # Identifiers only: never the body, which is already in the inbox.
  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.access.arn
    format = jsonencode({
      requestId = "$context.requestId"
      ip        = "$context.identity.sourceIp"
      route     = "$context.routeKey"
      path      = "$context.path"
      status    = "$context.status"
      latencyMs = "$context.responseLatency"
      error     = "$context.integrationErrorMessage"
    })
  }
}

resource "aws_lambda_permission" "api_gateway" {
  statement_id  = "AllowInvokeFromHttpApi"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.fn["receiver"].function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.http.execution_arn}/*/POST/webhooks/*"
}
