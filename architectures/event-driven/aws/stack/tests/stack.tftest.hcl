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
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::mock" }
  }
  mock_resource "aws_kinesis_firehose_delivery_stream" {
    defaults = { arn = "arn:aws:firehose:eu-west-1:000000000000:deliverystream/mock" }
  }
  mock_resource "aws_cloudwatch_event_bus" {
    defaults = { arn = "arn:aws:events:eu-west-1:000000000000:event-bus/mock" }
  }
  mock_resource "aws_lambda_function" {
    defaults = { arn = "arn:aws:lambda:eu-west-1:000000000000:function:mock" }
  }
  mock_resource "aws_sqs_queue" {
    defaults = { arn = "arn:aws:sqs:eu-west-1:000000000000:mock" }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:eu-west-1:000000000000:mock" }
  }
  mock_resource "aws_rds_cluster" {
    defaults = {
      arn                = "arn:aws:rds:eu-west-1:000000000000:cluster:mock"
      master_user_secret = [{ kms_key_id = "mock", secret_arn = "arn:aws:secretsmanager:eu-west-1:000000000000:secret:mock", secret_status = "active" }]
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
    condition     = aws_lambda_function.fn["orders"].function_name == "acme-dev-orders" && aws_lambda_function.fn["relay"].function_name == "acme-dev-relay"
    error_message = "functions must be <project>-<env>-<piece>"
  }
  assert {
    condition     = aws_cloudwatch_event_bus.main.name == "acme-dev-events" && aws_rds_cluster.main.cluster_identifier == "acme-dev-db"
    error_message = "bus and database must be <project>-<env>-events and <project>-<env>-db"
  }
  assert {
    condition     = aws_s3_bucket.analytics.bucket == "acme-dev-analytics-000000000000"
    error_message = "analytics bucket must be <project>-<env>-analytics-<account>"
  }
}

run "each_consumer_is_isolated_with_its_own_dlq_and_alarm" {
  command = apply

  assert {
    condition = alltrue([for c in ["billing", "notifications"] :
      jsondecode(aws_sqs_queue.consumer[c].redrive_policy).deadLetterTargetArn == aws_sqs_queue.dlq[c].arn
    ])
    error_message = "every consumer queue must redrive to its own DLQ"
  }
  assert {
    condition = alltrue([for c in ["billing", "notifications"] :
      aws_cloudwatch_event_target.consumer[c].arn == aws_sqs_queue.consumer[c].arn &&
      aws_cloudwatch_event_target.consumer[c].dead_letter_config[0].arn == aws_sqs_queue.dlq[c].arn
    ])
    error_message = "every rule must target its own consumer's queue, with that consumer's DLQ for delivery failures"
  }
  assert {
    condition     = aws_cloudwatch_event_target.analytics.dead_letter_config[0].arn == aws_sqs_queue.analytics_dlq.arn && aws_cloudwatch_event_target.analytics.input_path == "$.detail"
    error_message = "analytics must get the envelope only and have its own DLQ"
  }
  assert {
    condition = alltrue([for c in ["billing", "notifications"] :
      one(aws_lambda_event_source_mapping.consumer[c].scaling_config).maximum_concurrency == 5 &&
      contains(aws_lambda_event_source_mapping.consumer[c].function_response_types, "ReportBatchItemFailures")
    ])
    error_message = "consumers must be capped and report partial batch failures"
  }
  assert {
    condition     = toset(keys(aws_cloudwatch_metric_alarm.dlq)) == toset(["billing", "notifications", "analytics"])
    error_message = "billing, notifications and analytics DLQs must each have an alarm"
  }
  assert {
    condition     = alltrue([for a in values(aws_cloudwatch_metric_alarm.dlq) : a.threshold == 0 && a.comparison_operator == "GreaterThanThreshold"])
    error_message = "a single message in a DLQ must raise the alarm"
  }
}

run "consumers_only_touch_their_own_resources" {
  command = apply

  assert {
    condition = alltrue([for c in ["billing", "notifications"] :
      one([for s in data.aws_iam_policy_document.consumer[c].statement : s.resources if s.sid == "OwnQueue"]) == toset([aws_sqs_queue.consumer[c].arn]) &&
      one([for s in data.aws_iam_policy_document.consumer[c].statement : s.resources if s.sid == "OwnTable"]) == toset([aws_dynamodb_table.consumer[c].arn])
    ])
    error_message = "each consumer role must reach exactly its own queue and its own table"
  }
  assert {
    condition = alltrue([for c in ["billing", "notifications"] : alltrue([
      for s in data.aws_iam_policy_document.consumer[c].statement : !contains(s.resources, "*") if s.sid != "Tracing"
    ])])
    error_message = "no consumer statement may use a wildcard resource (X-Ray aside)"
  }
  assert {
    condition     = one([for s in data.aws_iam_policy_document.consumer["billing"].statement : s.actions if s.sid == "OwnTable"]) == toset(["dynamodb:PutItem"])
    error_message = "billing may only add charges"
  }
  assert {
    condition     = !anytrue([for s in data.aws_iam_policy_document.consumer["notifications"].statement : s.sid == "SendFromItsIdentityOnly"])
    error_message = "without notification_email the notifications role gets no SES permission"
  }
  assert {
    condition = (
      one([for s in data.aws_iam_policy_document.orders.statement : s.resources if s.sid == "OwnDatabaseLogin"]) == toset([aws_secretsmanager_secret.db_role["orders"].arn]) &&
      one([for s in data.aws_iam_policy_document.relay.statement : s.resources if s.sid == "OwnDatabaseLogin"]) == toset([aws_secretsmanager_secret.db_role["relay"].arn])
    )
    error_message = "orders and relay must each read only their own database login"
  }
  assert {
    condition     = !anytrue([for s in data.aws_iam_policy_document.orders.statement : contains(s.actions, "events:PutEvents")])
    error_message = "only the relay publishes events; the orders service writes to the outbox"
  }
}

run "everything_is_encrypted_with_the_stack_key" {
  command = apply

  assert {
    condition     = aws_kms_key.stack.enable_key_rotation
    error_message = "the stack key must rotate"
  }
  assert {
    condition = (
      aws_cloudwatch_event_bus.main.kms_key_identifier == aws_kms_key.stack.arn &&
      aws_cloudwatch_event_archive.main.kms_key_identifier == aws_kms_key.stack.arn &&
      aws_sns_topic.alarms.kms_master_key_id == aws_kms_key.stack.arn
    )
    error_message = "bus, archive and alarm topic must use the stack key"
  }
  assert {
    condition = alltrue(concat(
      [for q in values(aws_sqs_queue.consumer) : q.kms_master_key_id == aws_kms_key.stack.arn],
      [for q in values(aws_sqs_queue.dlq) : q.kms_master_key_id == aws_kms_key.stack.arn],
      [aws_sqs_queue.analytics_dlq.kms_master_key_id == aws_kms_key.stack.arn],
      [for t in values(aws_dynamodb_table.consumer) : t.server_side_encryption[0].kms_key_arn == aws_kms_key.stack.arn],
    ))
    error_message = "every queue, DLQ and table must use the stack key"
  }
  assert {
    condition = (
      aws_rds_cluster.main.storage_encrypted && aws_rds_cluster.main.kms_key_id == aws_kms_key.stack.arn &&
      aws_kinesis_firehose_delivery_stream.analytics.server_side_encryption[0].key_type == "CUSTOMER_MANAGED_CMK" &&
      one(one(aws_s3_bucket_server_side_encryption_configuration.analytics.rule).apply_server_side_encryption_by_default).sse_algorithm == "aws:kms"
    )
    error_message = "database, Firehose stream and lake bucket must be encrypted with KMS"
  }
}

run "outbox_database_needs_no_network_path" {
  command = plan

  assert {
    condition     = aws_rds_cluster.main.enable_http_endpoint && aws_rds_cluster.main.manage_master_user_password && aws_rds_cluster.main.master_password == null
    error_message = "the Data API must be on and the master password managed by RDS"
  }
  assert {
    condition     = alltrue([for i in aws_rds_cluster_instance.main : !i.publicly_accessible])
    error_message = "database instances must not be public"
  }
  assert {
    condition     = aws_rds_cluster.main.deletion_protection
    error_message = "deletion protection must default to on"
  }
  assert {
    condition     = aws_lambda_function.fn["relay"].reserved_concurrent_executions == 1 && aws_lambda_function.fn["relay"].timeout == 110
    error_message = "a single relay runs at a time, with 60 s on top of its polling window"
  }
}

run "dev_database_scales_to_zero" {
  command = plan

  variables {
    db_min_acu          = 0
    deletion_protection = false
    notification_email  = "orders@example.com"
  }

  assert {
    condition     = one(aws_rds_cluster.main.serverlessv2_scaling_configuration).seconds_until_auto_pause == 300
    error_message = "with 0 ACU minimum the cluster must pause after 5 idle minutes"
  }
  assert {
    condition     = length(aws_sesv2_email_identity.notifications) == 1 && aws_lambda_function.fn["notifications"].environment[0].variables.SENDER == "orders@example.com"
    error_message = "notification_email creates the SES identity and is passed to the consumer"
  }
}

run "roles_carry_the_permissions_boundary_when_given" {
  command = plan

  variables {
    permissions_boundary_arn = "arn:aws:iam::000000000000:policy/acme-ci-boundary"
  }

  assert {
    condition = alltrue(concat(
      [for r in values(aws_iam_role.fn) : r.permissions_boundary == "arn:aws:iam::000000000000:policy/acme-ci-boundary"],
      [for r in [aws_iam_role.scheduler, aws_iam_role.firehose, aws_iam_role.events_to_firehose, aws_iam_role.flow] :
      r.permissions_boundary == "arn:aws:iam::000000000000:policy/acme-ci-boundary"],
    ))
    error_message = "every role must carry the CI permissions boundary"
  }
}

run "rejects_bad_input" {
  command = plan

  variables {
    project                  = "Acme_Corp"
    consumer_max_concurrency = 1
  }

  expect_failures = [var.project, var.consumer_max_concurrency]
}
