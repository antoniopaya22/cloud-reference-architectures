# The only public entry point: an HTTP API with a JWT authorizer. It validates the caller's token against your
# identity provider and forwards the groups claim to the orchestrator in a header it overwrites, so a client can
# never choose its own groups. The orchestrator is reachable only through the VPC link.

resource "aws_apigatewayv2_api" "http" {
  name          = "${local.name}-rag"
  protocol_type = "HTTP"
}

resource "aws_apigatewayv2_authorizer" "jwt" {
  api_id           = aws_apigatewayv2_api.http.id
  name             = "jwt"
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]

  jwt_configuration {
    issuer   = var.jwt_issuer
    audience = var.jwt_audience
  }
}

resource "aws_security_group" "vpc_link" {
  name        = "${local.name}-vpc-link"
  description = "API Gateway VPC link: outbound to the orchestrator only"
  vpc_id      = aws_vpc.main.id
}

resource "aws_vpc_security_group_egress_rule" "vpc_link_to_orchestrator" {
  security_group_id            = aws_security_group.vpc_link.id
  description                  = "Forward to the orchestrator tasks"
  referenced_security_group_id = aws_security_group.orchestrator.id
  ip_protocol                  = "tcp"
  from_port                    = local.orchestrator_port
  to_port                      = local.orchestrator_port
}

resource "aws_apigatewayv2_vpc_link" "main" {
  name               = "${local.name}-rag"
  subnet_ids         = aws_subnet.private[*].id
  security_group_ids = [aws_security_group.vpc_link.id]
}

resource "aws_apigatewayv2_integration" "orchestrator" {
  api_id               = aws_apigatewayv2_api.http.id
  integration_type     = "HTTP_PROXY"
  integration_method   = "ANY"
  connection_type      = "VPC_LINK"
  connection_id        = aws_apigatewayv2_vpc_link.main.id
  integration_uri      = aws_service_discovery_service.orchestrator.arn
  timeout_milliseconds = 29000

  # "overwrite" replaces whatever the client sent in these headers with the validated claims.
  request_parameters = {
    "overwrite:header.x-caller-groups" = "$context.authorizer.claims.${var.jwt_groups_claim}"
    "overwrite:header.x-caller-sub"    = "$context.authorizer.claims.sub"
  }
}

resource "aws_apigatewayv2_route" "ask" {
  api_id             = aws_apigatewayv2_api.http.id
  route_key          = "POST /ask"
  target             = "integrations/${aws_apigatewayv2_integration.orchestrator.id}"
  authorization_type = "JWT"
  authorizer_id      = aws_apigatewayv2_authorizer.jwt.id
}

resource "aws_cloudwatch_log_group" "access" {
  name              = "/aws/apigateway/${local.name}-rag"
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

  # Who asked, when and how it went; never the question or the answer.
  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.access.arn
    format = jsonencode({
      requestId = "$context.requestId"
      sub       = "$context.authorizer.claims.sub"
      route     = "$context.routeKey"
      status    = "$context.status"
      latencyMs = "$context.responseLatency"
      error     = "$context.integrationErrorMessage"
    })
  }
}
