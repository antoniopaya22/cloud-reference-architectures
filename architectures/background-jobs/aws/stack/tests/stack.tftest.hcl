# Runs offline: `terraform test` in stack/ needs no AWS account. Runs that inspect values only known
# after apply (ARNs inside policies) use `command = apply`, which the mocked provider also fakes.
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
  # The provider validates ARNs passed between resources; random mock strings would not pass.
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:eu-west-1:000000000000:key/00000000-0000-0000-0000-000000000000" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::000000000000:role/mock" }
  }
  mock_resource "aws_lambda_function" {
    defaults = { arn = "arn:aws:lambda:eu-west-1:000000000000:function:mock" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::acme-dev-job-results-000000000000" }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:eu-west-1:000000000000:acme-dev-jobs-alarms" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:eu-west-1:000000000000:log-group:mock" }
  }
}

# Distinct ARNs for the two queues, so the redrive assertions compare something real.
override_resource {
  target = aws_sqs_queue.jobs
  values = { arn = "arn:aws:sqs:eu-west-1:000000000000:acme-dev-jobs" }
}

override_resource {
  target = aws_sqs_queue.dlq
  values = { arn = "arn:aws:sqs:eu-west-1:000000000000:acme-dev-jobs-dlq" }
}

variables {
  project     = "acme"
  environment = "dev"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = aws_sqs_queue.jobs.name == "acme-dev-jobs" && aws_sqs_queue.dlq.name == "acme-dev-jobs-dlq"
    error_message = "queues must be <project>-<env>-jobs and <project>-<env>-jobs-dlq"
  }
  assert {
    condition     = aws_lambda_function.worker.function_name == "acme-dev-worker" && aws_lambda_function.producer.function_name == "acme-dev-producer"
    error_message = "functions must be <project>-<env>-producer and <project>-<env>-worker"
  }
  assert {
    condition     = aws_s3_bucket.results.bucket == "acme-dev-job-results-000000000000"
    error_message = "results bucket must be <project>-<env>-job-results-<account>"
  }
}

run "queue_dead_letters_after_n_receives_and_alarms" {
  command = apply

  assert {
    condition     = jsondecode(aws_sqs_queue.jobs.redrive_policy).maxReceiveCount == 5
    error_message = "messages must move to the DLQ after five receives by default"
  }
  assert {
    condition     = jsondecode(aws_sqs_queue.jobs.redrive_policy).deadLetterTargetArn == aws_sqs_queue.dlq.arn
    error_message = "the jobs queue must dead-letter into the stack's DLQ"
  }
  assert {
    condition     = jsondecode(aws_sqs_queue_redrive_allow_policy.dlq.redrive_allow_policy).sourceQueueArns == [aws_sqs_queue.jobs.arn]
    error_message = "only the jobs queue may use the DLQ"
  }
  assert {
    condition     = aws_sqs_queue.jobs.visibility_timeout_seconds == 6 * aws_lambda_function.worker.timeout
    error_message = "visibility timeout must be six times the worker timeout"
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.dlq_not_empty.dimensions.QueueName == aws_sqs_queue.dlq.name && aws_cloudwatch_metric_alarm.dlq_not_empty.threshold == 0
    error_message = "an alarm must fire as soon as the DLQ holds a message"
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.oldest_message.metric_name == "ApproximateAgeOfOldestMessage"
    error_message = "an alarm must watch the age of the oldest job"
  }
}

run "worker_scales_on_the_queue_with_partial_batch_responses" {
  command = plan

  assert {
    condition     = contains(aws_lambda_event_source_mapping.worker.function_response_types, "ReportBatchItemFailures")
    error_message = "the worker must report failed items, not fail whole batches"
  }
  assert {
    condition     = aws_lambda_event_source_mapping.worker.scaling_config[0].maximum_concurrency == 5
    error_message = "maximum concurrency must cap the worker by default"
  }
  assert {
    condition     = aws_lambda_function.worker.architectures[0] == "arm64" && aws_lambda_function.worker.tracing_config[0].mode == "Active"
    error_message = "the worker should run on Graviton with tracing"
  }
}

run "identities_are_least_privilege" {
  command = apply

  # Producer: can send, cannot consume.
  assert {
    condition = alltrue([
      contains(flatten(data.aws_iam_policy_document.producer.statement[*].actions), "sqs:SendMessage"),
      !contains(flatten(data.aws_iam_policy_document.producer.statement[*].actions), "sqs:ReceiveMessage"),
      !contains(flatten(data.aws_iam_policy_document.producer.statement[*].actions), "sqs:DeleteMessage"),
      !contains(flatten(data.aws_iam_policy_document.producer.statement[*].actions), "s3:PutObject"),
    ])
    error_message = "the producer may only send to the queue"
  }
  # Worker: can consume and write results, cannot send.
  assert {
    condition = alltrue([
      contains(flatten(data.aws_iam_policy_document.worker.statement[*].actions), "sqs:ReceiveMessage"),
      contains(flatten(data.aws_iam_policy_document.worker.statement[*].actions), "sqs:DeleteMessage"),
      !contains(flatten(data.aws_iam_policy_document.worker.statement[*].actions), "sqs:SendMessage"),
      !contains(flatten(data.aws_iam_policy_document.worker.statement[*].actions), "s3:GetObject"),
    ])
    error_message = "the worker may only receive/delete messages and write results"
  }
  assert {
    condition     = one([for s in data.aws_iam_policy_document.worker.statement : s.resources if s.sid == "WriteResults"]) == toset(["${aws_s3_bucket.results.arn}/results/*"])
    error_message = "the worker may only write under results/ in this bucket"
  }
  assert {
    condition     = toset(flatten([for s in data.aws_iam_policy_document.scheduler.statement : s.actions if s.sid == "Enqueue"])) == toset(["sqs:SendMessage"])
    error_message = "the scheduler may only send messages"
  }
}

run "everything_is_encrypted_with_the_stack_key" {
  command = apply

  assert {
    condition = alltrue([
      aws_sqs_queue.jobs.kms_master_key_id == aws_kms_key.stack.arn,
      aws_sqs_queue.dlq.kms_master_key_id == aws_kms_key.stack.arn,
      aws_dynamodb_table.jobs.server_side_encryption[0].kms_key_arn == aws_kms_key.stack.arn,
      aws_sns_topic.alarms.kms_master_key_id == aws_kms_key.stack.arn,
      aws_scheduler_schedule.nightly_report.kms_key_arn == aws_kms_key.stack.arn,
    ])
    error_message = "queues, table, schedule payload and alarm topic must use the stack key"
  }
  assert {
    condition     = one(aws_s3_bucket_server_side_encryption_configuration.results.rule).apply_server_side_encryption_by_default[0].kms_master_key_id == aws_kms_key.stack.arn
    error_message = "results must be encrypted with the stack key"
  }
  assert {
    condition     = aws_kms_key.stack.enable_key_rotation
    error_message = "the stack key must rotate"
  }
  assert {
    condition     = aws_s3_bucket_public_access_block.results.restrict_public_buckets
    error_message = "the results bucket must never be public"
  }
}

run "schedule_enqueues_a_period_keyed_job" {
  command = plan

  assert {
    condition     = jsondecode(aws_scheduler_schedule.nightly_report.target[0].input).job_id == "nightly-report:<aws.scheduler.scheduled-time>"
    error_message = "each run must carry a job_id derived from its scheduled time (idempotency key)"
  }
  assert {
    condition     = aws_scheduler_schedule.nightly_report.schedule_expression_timezone == "UTC"
    error_message = "schedules run in UTC by default"
  }
  assert {
    condition     = length(aws_scheduler_schedule.nightly_report.target[0].dead_letter_config) == 1
    error_message = "a run that cannot be enqueued must be dead-lettered, not lost"
  }
}

run "roles_carry_the_permissions_boundary_when_given" {
  command = plan

  variables {
    permissions_boundary_arn = "arn:aws:iam::000000000000:policy/acme-ci-boundary"
  }

  assert {
    condition = alltrue([
      for r in [aws_iam_role.producer, aws_iam_role.worker, aws_iam_role.scheduler] :
      r.permissions_boundary == "arn:aws:iam::000000000000:policy/acme-ci-boundary"
    ])
    error_message = "every role must carry the CI permissions boundary"
  }
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    project                = "Acme_Corp"
    worker_timeout_seconds = 1800
    worker_max_concurrency = 1
  }

  expect_failures = [var.project, var.worker_timeout_seconds, var.worker_max_concurrency]
}
