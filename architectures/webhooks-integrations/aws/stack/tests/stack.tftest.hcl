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
  # Resources whose ARN another resource validates when the mock is applied.
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:eu-west-1:000000000000:key/mock" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::000000000000:role/mock" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:eu-west-1:000000000000:log-group:mock" }
  }
  mock_resource "aws_lambda_function" {
    defaults = {
      arn        = "arn:aws:lambda:eu-west-1:000000000000:function:mock"
      invoke_arn = "arn:aws:apigateway:eu-west-1:lambda:path/2015-03-31/functions/arn:aws:lambda:eu-west-1:000000000000:function:mock/invocations"
    }
  }
  mock_resource "aws_sqs_queue" {
    defaults = { arn = "arn:aws:sqs:eu-west-1:000000000000:mock" }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:eu-west-1:000000000000:mock" }
  }
  mock_resource "aws_apigatewayv2_api" {
    defaults = { execution_arn = "arn:aws:execute-api:eu-west-1:000000000000:mock" }
  }
  mock_resource "aws_apigatewayv2_stage" {
    defaults = { invoke_url = "https://mock.execute-api.eu-west-1.amazonaws.com/" }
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
    condition     = aws_lambda_function.fn["receiver"].function_name == "acme-dev-receiver" && aws_lambda_function.fn["processor"].function_name == "acme-dev-processor"
    error_message = "functions must be <project>-<env>-<piece>"
  }
  assert {
    condition     = aws_dynamodb_table.inbox.name == "acme-dev-inbox" && aws_sqs_queue.events.name == "acme-dev-events" && aws_sqs_queue.dlq.name == "acme-dev-events-dlq"
    error_message = "inbox, queue and DLQ must be <project>-<env>-inbox, -events and -events-dlq"
  }
  assert {
    condition     = aws_secretsmanager_secret.signing["example"].name == "acme-dev/webhooks/example"
    error_message = "signing secrets must be <project>-<env>/webhooks/<provider>"
  }
}

run "one_route_and_one_secret_per_provider" {
  command = apply

  variables {
    webhook_providers = ["stripe", "github"]
  }

  assert {
    condition     = toset([for r in values(aws_apigatewayv2_route.provider) : r.route_key]) == toset(["POST /webhooks/stripe", "POST /webhooks/github"])
    error_message = "each provider must get exactly its own POST route"
  }
  assert {
    condition     = toset(keys(aws_secretsmanager_secret.signing)) == toset(["stripe", "github"])
    error_message = "each provider must get its own signing secret"
  }
  assert {
    condition     = keys(jsondecode(aws_lambda_function.fn["receiver"].environment[0].variables.SIGNING_SECRET_ARNS)) == ["github", "stripe"]
    error_message = "the receiver must know the secret of every provider, and only of those"
  }
  assert {
    condition     = output.webhook_urls["stripe"] == "https://mock.execute-api.eu-west-1.amazonaws.com/webhooks/stripe"
    error_message = "webhook URL must be <stage URL>/webhooks/<provider>"
  }
}

run "queue_dead_letters_after_max_receives_and_alarms" {
  command = apply

  assert {
    condition = (
      jsondecode(aws_sqs_queue.events.redrive_policy).deadLetterTargetArn == aws_sqs_queue.dlq.arn &&
      jsondecode(aws_sqs_queue.events.redrive_policy).maxReceiveCount == 5
    )
    error_message = "the queue must move a message to its DLQ after max_receive_count deliveries"
  }
  assert {
    condition     = jsondecode(aws_sqs_queue_redrive_allow_policy.dlq.redrive_allow_policy).sourceQueueArns == [aws_sqs_queue.events.arn]
    error_message = "only the events queue may use the DLQ"
  }
  assert {
    condition     = aws_sqs_queue.events.visibility_timeout_seconds == 6 * aws_lambda_function.fn["processor"].timeout
    error_message = "visibility timeout must be six times the processor timeout"
  }
  assert {
    condition = (
      aws_cloudwatch_metric_alarm.dlq.dimensions.QueueName == aws_sqs_queue.dlq.name &&
      aws_cloudwatch_metric_alarm.dlq.threshold == 0 &&
      aws_cloudwatch_metric_alarm.dlq.comparison_operator == "GreaterThanThreshold"
    )
    error_message = "a single message in the DLQ must raise the alarm"
  }
  assert {
    condition = (
      contains(aws_lambda_event_source_mapping.processor.function_response_types, "ReportBatchItemFailures") &&
      one(aws_lambda_event_source_mapping.processor.scaling_config).maximum_concurrency == 5 &&
      aws_lambda_function.fn["processor"].reserved_concurrent_executions == 5
    )
    error_message = "the processor must report partial batch failures and be capped at the same concurrency on both sides"
  }
}

run "inbox_expires_and_is_recoverable" {
  command = plan

  assert {
    condition     = aws_dynamodb_table.inbox.ttl[0].enabled && aws_dynamodb_table.inbox.ttl[0].attribute_name == "expires_at"
    error_message = "the inbox must expire old events with TTL on expires_at"
  }
  assert {
    condition     = aws_dynamodb_table.inbox.billing_mode == "PAY_PER_REQUEST" && aws_dynamodb_table.inbox.point_in_time_recovery[0].enabled
    error_message = "the inbox must be on-demand with point-in-time recovery"
  }
  assert {
    condition     = aws_dynamodb_table.inbox.hash_key == "pk"
    error_message = "the inbox key must be pk (<provider>#<event id>), the receiver's duplicate check"
  }
}

run "everything_is_encrypted_with_the_stack_key" {
  command = apply

  assert {
    condition     = aws_kms_key.stack.enable_key_rotation
    error_message = "the stack key must rotate"
  }
  assert {
    condition = alltrue(concat(
      [for s in values(aws_secretsmanager_secret.signing) : s.kms_key_id == aws_kms_key.stack.arn],
      [
        aws_dynamodb_table.inbox.server_side_encryption[0].kms_key_arn == aws_kms_key.stack.arn,
        aws_sqs_queue.events.kms_master_key_id == aws_kms_key.stack.arn,
        aws_sqs_queue.dlq.kms_master_key_id == aws_kms_key.stack.arn,
        aws_sns_topic.alarms.kms_master_key_id == aws_kms_key.stack.arn,
        aws_cloudwatch_log_group.access.kms_key_id == aws_kms_key.stack.arn,
      ],
      [for g in values(aws_cloudwatch_log_group.fn) : g.kms_key_id == aws_kms_key.stack.arn],
    ))
    error_message = "secrets, inbox, queues, alarm topic and logs must use the stack key"
  }
}

run "only_the_receiver_reads_the_signing_secrets" {
  command = apply

  variables {
    webhook_providers = ["stripe", "github"]
  }

  assert {
    condition = (
      one([for s in data.aws_iam_policy_document.receiver.statement : s.resources if s.sid == "SigningSecrets"]) ==
      toset([aws_secretsmanager_secret.signing["stripe"].arn, aws_secretsmanager_secret.signing["github"].arn])
    )
    error_message = "the receiver must read exactly the signing secrets of the configured providers"
  }
  assert {
    condition     = !anytrue([for s in data.aws_iam_policy_document.processor.statement : anytrue([for a in s.actions : startswith(a, "secretsmanager:")])])
    error_message = "the processor must not read any secret"
  }
  assert {
    condition = (
      one([for s in data.aws_iam_policy_document.receiver.statement : s.actions if s.sid == "SendToQueue"]) == toset(["sqs:SendMessage"]) &&
      !anytrue([for s in data.aws_iam_policy_document.processor.statement : contains(s.actions, "sqs:SendMessage")])
    )
    error_message = "the receiver may only send to the queue and the processor may not send"
  }
  assert {
    condition = (
      one([for s in data.aws_iam_policy_document.receiver.statement : s.actions if s.sid == "Inbox"]) == toset(["dynamodb:PutItem", "dynamodb:UpdateItem"]) &&
      one([for s in data.aws_iam_policy_document.processor.statement : s.actions if s.sid == "Inbox"]) == toset(["dynamodb:GetItem", "dynamodb:UpdateItem"])
    )
    error_message = "neither function may delete or scan the inbox"
  }
  assert {
    condition = alltrue([for doc in [data.aws_iam_policy_document.receiver, data.aws_iam_policy_document.processor] :
      alltrue([for s in doc.statement : !contains(s.resources, "*") if s.sid != "Tracing"])
    ])
    error_message = "no statement may use a wildcard resource (X-Ray aside)"
  }
}

run "functions_are_bounded_and_traced" {
  command = plan

  assert {
    condition     = aws_apigatewayv2_stage.default.default_route_settings[0].throttling_rate_limit == 50
    error_message = "the stage must be throttled"
  }
  assert {
    condition     = aws_lambda_function.fn["receiver"].reserved_concurrent_executions == 20 && aws_lambda_function.fn["receiver"].timeout == 10
    error_message = "the receiver must be capped and short-lived"
  }
  assert {
    condition     = alltrue([for f in values(aws_lambda_function.fn) : f.architectures[0] == "arm64" && f.tracing_config[0].mode == "Active"])
    error_message = "functions must run on Graviton with X-Ray"
  }
  assert {
    condition     = aws_lambda_function.fn["processor"].environment[0].variables.TARGET_URL == ""
    error_message = "without target_url the processor only logs"
  }
}

run "prod_protections_differ_from_dev" {
  command = plan

  variables {
    environment         = "prod"
    deletion_protection = true
  }

  assert {
    condition     = aws_dynamodb_table.inbox.deletion_protection_enabled && aws_secretsmanager_secret.signing["example"].recovery_window_in_days == 30
    error_message = "prod protects the inbox and keeps deleted secrets recoverable for 30 days"
  }
}

run "dev_can_be_torn_down" {
  command = plan

  variables {
    deletion_protection = false
  }

  assert {
    condition     = !aws_dynamodb_table.inbox.deletion_protection_enabled && aws_secretsmanager_secret.signing["example"].recovery_window_in_days == 7
    error_message = "dev drops the protections"
  }
}

run "roles_carry_the_permissions_boundary_when_given" {
  command = plan

  variables {
    permissions_boundary_arn = "arn:aws:iam::000000000000:policy/acme-ci-boundary"
  }

  assert {
    condition     = alltrue([for r in values(aws_iam_role.fn) : r.permissions_boundary == "arn:aws:iam::000000000000:policy/acme-ci-boundary"])
    error_message = "every role must carry the CI permissions boundary"
  }
}

run "rejects_bad_input" {
  command = plan

  variables {
    project                   = "Acme_Corp"
    webhook_providers         = ["Bad Name"]
    processor_max_concurrency = 1
    target_url                = "http://plain.example.com"
  }

  expect_failures = [var.project, var.webhook_providers, var.processor_max_concurrency, var.target_url]
}
