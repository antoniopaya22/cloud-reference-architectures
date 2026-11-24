# The orchestrator: one Fargate service in the private subnets, registered in Cloud Map so the API Gateway VPC
# link can reach it without a load balancer. A collector sidecar ships its OpenTelemetry spans to X-Ray.

resource "aws_ecs_cluster" "main" {
  name = local.name

  setting {
    name  = "containerInsights"
    value = "enabled"
  }
}

resource "aws_cloudwatch_log_group" "orchestrator" {
  name              = "/ecs/${local.name}-orchestrator"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.stack.arn
  # checkov:skip=CKV_AWS_338:Retention is set per environment (log_retention_days); keep a year where audit rules require it.
}

locals {
  # Traces only: receive OTLP from the app on localhost, export to X-Ray through the VPC endpoint.
  otel_collector_config = yamlencode({
    receivers  = { otlp = { protocols = { grpc = { endpoint = "127.0.0.1:4317" } } } }
    processors = { batch = {} }
    exporters  = { awsxray = { region = local.region } }
    service    = { pipelines = { traces = { receivers = ["otlp"], processors = ["batch"], exporters = ["awsxray"] } } }
  })

  log_configuration = {
    for c in ["orchestrator", "otel-collector"] : c => {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.orchestrator.name
        awslogs-region        = local.region
        awslogs-stream-prefix = c
      }
    }
  }
}

resource "aws_ecs_task_definition" "orchestrator" {
  family                   = "${local.name}-orchestrator"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.orchestrator_cpu
  memory                   = var.orchestrator_memory_mb
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.orchestrator.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  container_definitions = jsonencode([
    {
      name                   = "orchestrator"
      image                  = local.orchestrator_image
      essential              = true
      readonlyRootFilesystem = true
      portMappings           = [{ containerPort = local.orchestrator_port, protocol = "tcp" }]

      # Identifiers only. Credentials come from the task role (Bedrock, IAM database token); no API keys.
      environment = [
        { name = "AWS_REGION", value = local.region },
        { name = "DB_HOST", value = aws_rds_cluster.main.endpoint },
        { name = "DB_PORT", value = "5432" },
        { name = "DB_NAME", value = local.db_name },
        { name = "DB_USER", value = local.db_query_user },
        { name = "CHAT_MODEL", value = local.chat_model_invoke_id },
        { name = "EMBEDDING_MODEL", value = var.embedding_model_id },
        { name = "EMBEDDING_DIM", value = tostring(var.embedding_dimensions) },
        { name = "GUARDRAIL_ID", value = aws_bedrock_guardrail.main.guardrail_id },
        { name = "GUARDRAIL_VERSION", value = aws_bedrock_guardrail_version.main.version },
        { name = "TOP_K", value = tostring(var.top_k) },
        { name = "MAX_OUTPUT_TOKENS", value = tostring(var.max_output_tokens) },
        { name = "CALLER_GROUPS_HEADER", value = "x-caller-groups" },
        { name = "LOG_PROMPTS", value = tostring(var.log_prompts) },
        { name = "OTEL_SERVICE_NAME", value = "${local.name}-orchestrator" },
        { name = "OTEL_EXPORTER_OTLP_ENDPOINT", value = "http://127.0.0.1:4317" },
      ]

      healthCheck = {
        command     = ["CMD", "python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:${local.orchestrator_port}/healthz', timeout=2)"]
        interval    = 15
        timeout     = 5
        retries     = 3
        startPeriod = 20
      }

      dependsOn        = [{ containerName = "otel-collector", condition = "START" }]
      logConfiguration = local.log_configuration["orchestrator"]
    },
    {
      name                   = "otel-collector"
      image                  = local.otel_collector_image
      essential              = false # losing traces must not take the API down
      readonlyRootFilesystem = true
      environment            = [{ name = "AOT_CONFIG_CONTENT", value = local.otel_collector_config }]
      logConfiguration       = local.log_configuration["otel-collector"]
    },
  ])
}

resource "aws_security_group" "orchestrator" {
  name        = "${local.name}-orchestrator"
  description = "Orchestrator tasks: inbound from the API Gateway VPC link, outbound to the database and VPC endpoints"
  vpc_id      = aws_vpc.main.id
}

resource "aws_vpc_security_group_ingress_rule" "orchestrator_from_vpc_link" {
  security_group_id            = aws_security_group.orchestrator.id
  description                  = "Requests from API Gateway (VPC link)"
  referenced_security_group_id = aws_security_group.vpc_link.id
  ip_protocol                  = "tcp"
  from_port                    = local.orchestrator_port
  to_port                      = local.orchestrator_port
}

resource "aws_vpc_security_group_egress_rule" "orchestrator_to_endpoints" {
  security_group_id            = aws_security_group.orchestrator.id
  description                  = "Interface VPC endpoints (Bedrock runtime, ECR, Logs, X-Ray)"
  referenced_security_group_id = aws_security_group.endpoints.id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
}

resource "aws_vpc_security_group_egress_rule" "orchestrator_to_s3" {
  security_group_id = aws_security_group.orchestrator.id
  description       = "S3 gateway endpoint (ECR image layers)"
  prefix_list_id    = aws_vpc_endpoint.s3.prefix_list_id
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "orchestrator_to_db" {
  security_group_id            = aws_security_group.orchestrator.id
  description                  = "PostgreSQL"
  referenced_security_group_id = aws_security_group.db.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

# --- service discovery -------------------------------------------------------

resource "aws_service_discovery_private_dns_namespace" "main" {
  name        = "${local.name}.internal"
  description = "Private names of the ${local.name} services"
  vpc         = aws_vpc.main.id
}

resource "aws_service_discovery_service" "orchestrator" {
  name = "orchestrator"

  dns_config {
    namespace_id   = aws_service_discovery_private_dns_namespace.main.id
    routing_policy = "MULTIVALUE"

    dns_records {
      type = "SRV" # carries the port, which the API Gateway private integration needs
      ttl  = 10
    }
  }
}

resource "aws_ecs_service" "orchestrator" {
  name                   = "orchestrator"
  cluster                = aws_ecs_cluster.main.id
  task_definition        = aws_ecs_task_definition.orchestrator.arn
  desired_count          = var.orchestrator_min_tasks
  launch_type            = "FARGATE"
  platform_version       = "LATEST"
  propagate_tags         = "SERVICE"
  enable_execute_command = false

  network_configuration {
    subnets          = aws_subnet.private[*].id
    security_groups  = [aws_security_group.orchestrator.id]
    assign_public_ip = false
  }

  service_registries {
    registry_arn   = aws_service_discovery_service.orchestrator.arn
    container_name = "orchestrator"
    container_port = local.orchestrator_port
  }

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  # Auto scaling owns the task count after the first apply.
  lifecycle {
    ignore_changes = [desired_count]
  }

  depends_on = [aws_iam_role_policy.execution]
}

resource "aws_appautoscaling_target" "orchestrator" {
  service_namespace  = "ecs"
  resource_id        = "service/${aws_ecs_cluster.main.name}/${aws_ecs_service.orchestrator.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  min_capacity       = var.orchestrator_min_tasks
  max_capacity       = var.orchestrator_max_tasks
}

resource "aws_appautoscaling_policy" "orchestrator_cpu" {
  name               = "${local.name}-orchestrator-cpu"
  service_namespace  = aws_appautoscaling_target.orchestrator.service_namespace
  resource_id        = aws_appautoscaling_target.orchestrator.resource_id
  scalable_dimension = aws_appautoscaling_target.orchestrator.scalable_dimension
  policy_type        = "TargetTrackingScaling"

  target_tracking_scaling_policy_configuration {
    target_value = 60
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
  }
}
