# The API: one Fargate service in the private subnets, behind the ALB, without a public IP.

resource "aws_ecr_pull_through_cache_rule" "ecr_public" {
  count = var.create_ecr_public_cache_rule && var.ecr_public_cache_prefix != null ? 1 : 0

  ecr_repository_prefix = var.ecr_public_cache_prefix
  upstream_registry_url = "public.ecr.aws"
}

resource "aws_ecs_cluster" "main" {
  name = local.name

  setting {
    name  = "containerInsights"
    value = "enabled"
  }
}

resource "aws_cloudwatch_log_group" "api" {
  name              = "/ecs/${local.name}-api"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.stack.arn
  # checkov:skip=CKV_AWS_338:Retention is set per environment (log_retention_days); keep a year where audit rules require it.
}

# Application secret generated without touching the state: ephemeral value + write-only argument.
ephemeral "random_password" "app" {
  length  = 64
  special = false
}

resource "aws_secretsmanager_secret" "app" {
  name                    = "${local.name}/api/session-secret"
  description             = "Session signing key of the API"
  kms_key_id              = aws_kms_key.stack.arn
  recovery_window_in_days = 7

  # checkov:skip=CKV2_AWS_57:Rotated by bumping app_secret_version; a rotation Lambda only makes sense with app-specific logic.
}

resource "aws_secretsmanager_secret_version" "app" {
  secret_id                = aws_secretsmanager_secret.app.id
  secret_string_wo         = ephemeral.random_password.app.result
  secret_string_wo_version = var.app_secret_version
}

resource "aws_ecs_task_definition" "api" {
  family                   = "${local.name}-api"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.api_cpu
  memory                   = var.api_memory_mb
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = var.api_cpu_architecture
  }

  container_definitions = jsonencode([{
    name      = "api"
    image     = local.api_image
    essential = true

    portMappings = [{ containerPort = var.api_port, protocol = "tcp" }]

    # Connection details only; credentials come from IAM (database, cache) or Secrets Manager.
    environment = [
      { name = "DB_HOST", value = aws_rds_cluster.main.endpoint },
      { name = "DB_PORT", value = "5432" },
      { name = "DB_NAME", value = aws_rds_cluster.main.database_name },
      { name = "DB_USER", value = local.db_app_user },
      { name = "DB_AUTH", value = "iam" },
      { name = "CACHE_HOST", value = aws_elasticache_serverless_cache.main.endpoint[0].address },
      { name = "CACHE_PORT", value = tostring(aws_elasticache_serverless_cache.main.endpoint[0].port) },
      { name = "CACHE_USER", value = aws_elasticache_user.api.user_name },
      { name = "CACHE_TLS", value = "true" },
    ]

    secrets = [
      { name = "SESSION_SECRET", valueFrom = aws_secretsmanager_secret.app.arn },
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.api.name
        awslogs-region        = local.region
        awslogs-stream-prefix = "api"
      }
    }

    # The placeholder image writes to /var/cache/nginx; set true for an image that does not write to its filesystem.
    readonlyRootFilesystem = false
  }])

  # checkov:skip=CKV_AWS_336:The default placeholder image needs a writable filesystem; switch to true with your own image.
}

resource "aws_security_group" "api" {
  name        = "${local.name}-api"
  description = "API tasks: inbound from the ALB, outbound to data stores and VPC endpoints"
  vpc_id      = aws_vpc.main.id
}

resource "aws_vpc_security_group_ingress_rule" "api_from_alb" {
  security_group_id            = aws_security_group.api.id
  description                  = "Traffic from the load balancer"
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = var.api_port
  to_port                      = var.api_port

  # checkov:skip=CKV_AWS_260:The source is the ALB security group, not 0.0.0.0/0; port 80 is just the placeholder's port.
}

resource "aws_vpc_security_group_egress_rule" "api_to_endpoints" {
  security_group_id            = aws_security_group.api.id
  description                  = "Interface VPC endpoints (ECR, Secrets Manager, Logs)"
  referenced_security_group_id = aws_security_group.endpoints.id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
}

resource "aws_vpc_security_group_egress_rule" "api_to_s3" {
  security_group_id = aws_security_group.api.id
  description       = "S3 gateway endpoint (ECR image layers)"
  prefix_list_id    = aws_vpc_endpoint.s3.prefix_list_id
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "api_to_db" {
  security_group_id            = aws_security_group.api.id
  description                  = "PostgreSQL"
  referenced_security_group_id = aws_security_group.db.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_egress_rule" "api_to_cache" {
  security_group_id            = aws_security_group.api.id
  description                  = "Valkey (primary 6379, read replicas 6380)"
  referenced_security_group_id = aws_security_group.cache.id
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6380
}

resource "aws_vpc_security_group_egress_rule" "api_to_internet" {
  count = var.nat_gateway ? 1 : 0

  security_group_id = aws_security_group.api.id
  description       = "HTTPS to the internet through the NAT gateway"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_ecs_service" "api" {
  name                              = "api"
  cluster                           = aws_ecs_cluster.main.id
  task_definition                   = aws_ecs_task_definition.api.arn
  desired_count                     = var.api_min_tasks
  launch_type                       = "FARGATE"
  platform_version                  = "LATEST"
  propagate_tags                    = "SERVICE"
  enable_execute_command            = false
  health_check_grace_period_seconds = 30

  network_configuration {
    subnets          = aws_subnet.private[*].id
    security_groups  = [aws_security_group.api.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.api.arn
    container_name   = "api"
    container_port   = var.api_port
  }

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  # CI registers new task definition revisions and updates the service; auto scaling owns the task count.
  # Without this, the next `terraform apply` would roll the service back to the revision in the state.
  lifecycle {
    ignore_changes = [task_definition, desired_count]
  }

  depends_on = [aws_lb_listener_rule.api, aws_iam_role_policy.execution]
}

resource "aws_appautoscaling_target" "api" {
  service_namespace  = "ecs"
  resource_id        = "service/${aws_ecs_cluster.main.name}/${aws_ecs_service.api.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  min_capacity       = var.api_min_tasks
  max_capacity       = var.api_max_tasks
}

resource "aws_appautoscaling_policy" "api_cpu" {
  name               = "${local.name}-api-cpu"
  service_namespace  = aws_appautoscaling_target.api.service_namespace
  resource_id        = aws_appautoscaling_target.api.resource_id
  scalable_dimension = aws_appautoscaling_target.api.scalable_dimension
  policy_type        = "TargetTrackingScaling"

  target_tracking_scaling_policy_configuration {
    target_value = 60
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
  }
}
