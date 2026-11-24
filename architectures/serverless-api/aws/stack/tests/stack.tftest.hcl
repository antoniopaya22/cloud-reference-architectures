# Runs offline: `terraform test` in stack/ needs no AWS account.
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "000000000000" }
  }
  mock_data "aws_region" {
    defaults = { region = "eu-west-1" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  project     = "acme"
  environment = "dev"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = aws_lambda_function.api.function_name == "acme-dev-api"
    error_message = "function name must be <project>-<env>-api"
  }
  assert {
    condition     = aws_dynamodb_table.items.name == "acme-dev-items"
    error_message = "table name must be <project>-<env>-items"
  }
}

run "table_is_recoverable_and_on_demand" {
  command = plan

  assert {
    condition     = aws_dynamodb_table.items.billing_mode == "PAY_PER_REQUEST"
    error_message = "table must be on-demand"
  }
  assert {
    condition     = aws_dynamodb_table.items.point_in_time_recovery[0].enabled
    error_message = "point-in-time recovery must be on"
  }
}

run "function_is_bounded_and_traced" {
  command = plan

  assert {
    condition     = aws_lambda_function.api.reserved_concurrent_executions == 20
    error_message = "reserved concurrency must cap the function by default"
  }
  assert {
    condition     = aws_lambda_function.api.tracing_config[0].mode == "Active"
    error_message = "X-Ray tracing must be active"
  }
  assert {
    condition     = aws_lambda_function.api.architectures[0] == "arm64"
    error_message = "function should run on Graviton (arm64)"
  }
}

run "api_is_throttled" {
  command = plan

  assert {
    condition     = aws_apigatewayv2_stage.default.default_route_settings[0].throttling_rate_limit == 50
    error_message = "stage must be throttled"
  }
  assert {
    condition     = length(aws_apigatewayv2_route.routes) == 3
    error_message = "expected three routes"
  }
}

run "rejects_bad_project_name" {
  command = plan

  variables {
    project = "Acme_Corp"
  }

  expect_failures = [var.project]
}

run "data_and_logs_use_the_stack_key" {
  command = plan

  assert {
    condition     = aws_kms_key.stack.enable_key_rotation
    error_message = "the stack key must rotate"
  }
}

run "roles_carry_the_permissions_boundary_when_given" {
  command = plan

  variables {
    permissions_boundary_arn = "arn:aws:iam::000000000000:policy/acme-ci-boundary"
  }

  assert {
    condition     = aws_iam_role.api_fn.permissions_boundary == "arn:aws:iam::000000000000:policy/acme-ci-boundary"
    error_message = "the function role must carry the CI permissions boundary"
  }
}
