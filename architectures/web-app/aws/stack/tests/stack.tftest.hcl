# Runs offline: `terraform test` in stack/ needs no AWS account.
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "000000000000" }
  }
  mock_data "aws_region" {
    defaults = { region = "eu-west-1" }
  }
  mock_data "aws_availability_zones" {
    defaults = { names = ["eu-west-1a", "eu-west-1b", "eu-west-1c"] }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ec2_managed_prefix_list" {
    defaults = { id = "pl-cloudfront" }
  }
  # Resources whose ARN another resource validates when the mock is applied.
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::000000000000:role/mock" }
  }
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:eu-west-1:000000000000:key/mock" }
  }
  mock_resource "aws_lb" {
    defaults = { arn = "arn:aws:elasticloadbalancing:eu-west-1:000000000000:loadbalancer/app/mock/0" }
  }
  mock_resource "aws_lb_listener" {
    defaults = { arn = "arn:aws:elasticloadbalancing:eu-west-1:000000000000:listener/app/mock/0/0" }
  }
  mock_resource "aws_lb_target_group" {
    defaults = { arn = "arn:aws:elasticloadbalancing:eu-west-1:000000000000:targetgroup/mock/0" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:eu-west-1:000000000000:log-group:mock" }
  }
  mock_resource "aws_cloudfront_function" {
    defaults = { arn = "arn:aws:cloudfront::000000000000:function/mock" }
  }
  mock_resource "aws_wafv2_web_acl" {
    defaults = { arn = "arn:aws:wafv2:us-east-1:000000000000:global/webacl/mock/0" }
  }
  mock_resource "aws_elasticache_serverless_cache" {
    defaults = { endpoint = [{ address = "cache.example.internal", port = 6379 }] }
  }
  mock_resource "aws_rds_cluster" {
    defaults = {
      endpoint            = "db.example.internal"
      cluster_resource_id = "cluster-MOCK"
      master_user_secret  = [{ kms_key_id = "mock", secret_arn = "arn:aws:secretsmanager:eu-west-1:000000000000:secret:mock", secret_status = "active" }]
    }
  }
}

mock_provider "random" {}

variables {
  project     = "acme"
  environment = "dev"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = aws_ecs_cluster.main.name == "acme-dev"
    error_message = "cluster name must be <project>-<env>"
  }
  assert {
    condition     = aws_rds_cluster.main.cluster_identifier == "acme-dev-db"
    error_message = "database name must be <project>-<env>-db"
  }
  assert {
    condition     = aws_elasticache_serverless_cache.main.name == "acme-dev-cache"
    error_message = "cache name must be <project>-<env>-cache"
  }
  assert {
    condition     = aws_s3_bucket.spa.bucket == "acme-dev-spa-000000000000"
    error_message = "SPA bucket must be <project>-<env>-spa-<account>"
  }
}

run "api_is_only_reachable_through_cloudfront" {
  command = plan

  assert {
    condition     = one(aws_ecs_service.api.network_configuration).assign_public_ip == false
    error_message = "API tasks must not get a public IP"
  }
  assert {
    condition     = aws_vpc_security_group_ingress_rule.alb_from_cloudfront.prefix_list_id == "pl-cloudfront"
    error_message = "the ALB must only admit the CloudFront origin-facing prefix list"
  }
  assert {
    condition     = one([for c in aws_lb_listener_rule.api.condition : c.http_header[0].http_header_name if length(c.http_header) > 0]) == "X-Origin-Verify"
    error_message = "the API rule must require the origin-verify header"
  }
  assert {
    condition     = aws_lb_listener.api.default_action[0].fixed_response[0].status_code == "403"
    error_message = "requests without the header must get a 403"
  }
  assert {
    condition     = length(aws_nat_gateway.main) == 0 && length(aws_vpc_endpoint.interface) == 4
    error_message = "by default there is no NAT gateway and four interface endpoints"
  }
}

run "task_definition_wiring" {
  command = apply

  override_resource {
    target = aws_iam_role.task
    values = { arn = "arn:aws:iam::000000000000:role/acme-dev-api-task" }
  }
  override_resource {
    target = aws_iam_role.execution
    values = { arn = "arn:aws:iam::000000000000:role/acme-dev-api-execution" }
  }

  assert {
    condition = (
      aws_ecs_task_definition.api.task_role_arn == aws_iam_role.task.arn &&
      aws_ecs_task_definition.api.execution_role_arn == aws_iam_role.execution.arn &&
      aws_iam_role.task.arn != aws_iam_role.execution.arn
    )
    error_message = "task role and execution role must be different roles"
  }
  assert {
    condition     = startswith(jsondecode(aws_ecs_task_definition.api.container_definitions)[0].image, "000000000000.dkr.ecr.eu-west-1.amazonaws.com/ecr-public/nginx/")
    error_message = "ECR Public images must be pulled through the account's ECR cache (no NAT needed)"
  }
  assert {
    condition     = !anytrue([for e in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : can(regex("(?i)password", e.name))])
    error_message = "no password may be passed as a plain environment variable"
  }
}

run "database_credentials_never_reach_terraform" {
  command = plan

  assert {
    condition     = aws_rds_cluster.main.manage_master_user_password && aws_rds_cluster.main.master_password == null
    error_message = "the master password must be managed by RDS in Secrets Manager"
  }
  assert {
    condition     = aws_rds_cluster.main.iam_database_authentication_enabled && aws_rds_cluster.main.storage_encrypted
    error_message = "IAM authentication and storage encryption must be on"
  }
  assert {
    condition     = aws_rds_cluster.main.deletion_protection
    error_message = "deletion protection must default to on"
  }
}

run "cache_is_valkey_with_iam_auth" {
  command = plan

  assert {
    condition     = aws_elasticache_serverless_cache.main.engine == "valkey"
    error_message = "cache must run Valkey"
  }
  assert {
    condition     = aws_elasticache_user.api.authentication_mode[0].type == "iam"
    error_message = "the API must authenticate to the cache with IAM, not a password"
  }
}

run "nat_gateway_is_opt_in" {
  command = plan

  variables {
    nat_gateway = true
  }

  assert {
    condition     = length(aws_nat_gateway.main) == 1 && length(aws_vpc_security_group_egress_rule.api_to_internet) == 1
    error_message = "nat_gateway = true adds one NAT gateway and the matching egress rule"
  }
}

run "https_to_origin_when_certificate_given" {
  command = plan

  variables {
    alb_certificate_arn    = "arn:aws:acm:eu-west-1:000000000000:certificate/mock"
    alb_origin_domain_name = "origin.example.com"
  }

  assert {
    condition     = aws_lb_listener.api.protocol == "HTTPS" && aws_lb_listener.api.port == 443
    error_message = "the ALB must listen on HTTPS when a certificate is given"
  }
  assert {
    condition     = aws_wafv2_web_acl.edge.scope == "CLOUDFRONT" && aws_wafv2_web_acl.edge.region == "us-east-1"
    error_message = "the web ACL must be CloudFront-scoped in us-east-1"
  }
}

run "rejects_bad_project_name" {
  command = plan

  variables {
    project = "Acme_Corp"
  }

  expect_failures = [var.project]
}
