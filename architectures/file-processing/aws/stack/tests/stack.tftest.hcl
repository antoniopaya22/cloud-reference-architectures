# Runs offline: `terraform test` in stack/ needs no AWS account.
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "000000000000" }
  }
  mock_data "aws_region" {
    defaults = { region = "eu-west-1" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  # Arguments that take an ARN are validated even with mocks.
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:eu-west-1:000000000000:key/00000000-0000-0000-0000-000000000000" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::000000000000:role/mock" }
  }
  mock_resource "aws_sqs_queue" {
    defaults = { arn = "arn:aws:sqs:eu-west-1:000000000000:mock" }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:eu-west-1:000000000000:mock" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:eu-west-1:000000000000:log-group:mock" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::acme-dev-uploads-000000000000" }
  }
  mock_resource "aws_cloudwatch_event_rule" {
    defaults = { arn = "arn:aws:events:eu-west-1:000000000000:rule/mock" }
  }
  mock_resource "aws_dynamodb_table" {
    defaults = { arn = "arn:aws:dynamodb:eu-west-1:000000000000:table/mock" }
  }
  mock_resource "aws_apigatewayv2_api" {
    defaults = { execution_arn = "arn:aws:execute-api:eu-west-1:000000000000:mock" }
  }
  mock_resource "aws_lambda_function" {
    defaults = { arn = "arn:aws:lambda:eu-west-1:000000000000:function:mock" }
  }
}

variables {
  project     = "acme"
  environment = "dev"
}

run "scan_is_a_gate_not_a_side_branch" {
  command = apply

  assert {
    condition     = aws_guardduty_malware_protection_plan.uploads.actions[0].tagging[0].status == "ENABLED"
    error_message = "GuardDuty must tag scanned objects; the bucket policy gates reads on that tag"
  }
  assert {
    condition     = aws_guardduty_malware_protection_plan.uploads.protected_resource[0].s3_bucket[0].object_prefixes == toset(["incoming/"])
    error_message = "scanning must cover the upload prefix"
  }
  assert {
    condition = anytrue([
      for s in data.aws_iam_policy_document.uploads.statement : s.effect == "Deny" && contains(s.actions, "s3:GetObject") && anytrue([
        for c in s.condition : c.variable == "s3:ExistingObjectTag/GuardDutyMalwareScanStatus" && toset(c.values) == toset(["NO_THREATS_FOUND"])
      ])
    ])
    error_message = "the bucket policy must deny reads of objects not tagged NO_THREATS_FOUND"
  }
  assert {
    condition = anytrue([
      for s in data.aws_iam_policy_document.uploads.statement : s.effect == "Deny" && contains(s.actions, "s3:PutObjectTagging")
    ])
    error_message = "only the scanner may write the tag that decides access"
  }
  assert {
    condition     = strcontains(aws_cloudwatch_event_rule.scan_result.event_pattern, "GuardDuty Malware Protection Object Scan Result")
    error_message = "the processor must be triggered by the scan verdict, not by object creation"
  }
}

run "api_can_only_sign_uploads" {
  command = apply

  assert {
    condition = alltrue([
      for s in data.aws_iam_policy_document.api_fn.statement : alltrue([
        for a in s.actions : !startswith(a, "s3:") || a == "s3:PutObject"
      ])
    ])
    error_message = "the API role may only put objects, never read or delete them"
  }
  assert {
    condition = alltrue(flatten([
      for s in data.aws_iam_policy_document.api_fn.statement : [
        for r in s.resources : endswith(r, "/incoming/*") if contains(s.actions, "s3:PutObject")
      ]
    ]))
    error_message = "the API may only put objects under incoming/"
  }
  assert {
    condition     = length(aws_apigatewayv2_authorizer.jwt) == 0 && aws_apigatewayv2_route.routes["POST /uploads"].authorization_type == "NONE"
    error_message = "without an issuer the routes stay open (dev)"
  }
}

run "processor_reads_but_never_writes_files" {
  command = apply

  assert {
    condition = alltrue([
      for s in data.aws_iam_policy_document.processor.statement : alltrue([
        for a in s.actions : !startswith(a, "s3:") || contains(["s3:GetObject", "s3:GetObjectVersion"], a)
      ])
    ])
    error_message = "the processor may only read uploads"
  }
  assert {
    condition = alltrue(flatten([
      for s in data.aws_iam_policy_document.processor.statement : [
        for c in s.condition : toset(c.values) == toset(["textract.amazonaws.com"]) if contains(s.actions, "iam:PassRole")
      ]
    ]))
    error_message = "the processor may pass its role to Textract only"
  }
  assert {
    condition     = aws_lambda_event_source_mapping.processor.function_response_types == toset(["ReportBatchItemFailures"])
    error_message = "only failed messages should be retried"
  }
  assert {
    condition     = jsondecode(aws_sqs_queue.processor.redrive_policy).maxReceiveCount == 5
    error_message = "failing messages must end in the dead-letter queue"
  }
  assert {
    condition     = aws_lambda_function.processor.reserved_concurrent_executions == 5
    error_message = "the processor must be capped to protect Textract quotas"
  }
}

run "everything_uses_the_stack_key" {
  command = apply

  assert {
    condition     = aws_kms_key.stack.enable_key_rotation
    error_message = "the stack key must rotate"
  }
  assert {
    condition = alltrue([
      for r in aws_s3_bucket_server_side_encryption_configuration.uploads.rule : r.apply_server_side_encryption_by_default[0].kms_master_key_id == aws_kms_key.stack.arn
    ])
    error_message = "uploads must be encrypted with the stack key"
  }
  assert {
    condition = alltrue([
      aws_dynamodb_table.files.server_side_encryption[0].kms_key_arn == aws_kms_key.stack.arn,
      aws_sqs_queue.processor.kms_master_key_id == aws_kms_key.stack.arn,
      aws_sqs_queue.processor_dlq.kms_master_key_id == aws_kms_key.stack.arn,
      aws_sns_topic.textract.kms_master_key_id == aws_kms_key.stack.arn,
      aws_sns_topic.alerts.kms_master_key_id == aws_kms_key.stack.arn,
    ])
    error_message = "table, queues and topics must use the stack key"
  }
  assert {
    condition     = aws_s3_bucket_public_access_block.uploads.restrict_public_buckets && aws_s3_bucket_public_access_block.uploads.block_public_policy
    error_message = "the uploads bucket must never be public"
  }
}

run "names_cors_and_lifecycle" {
  command = plan

  variables {
    cors_allowed_origins = ["https://app.example.com"]
  }

  assert {
    condition = anytrue([
      for r in aws_s3_bucket_lifecycle_configuration.uploads.rule : length(r.abort_incomplete_multipart_upload) > 0 && r.abort_incomplete_multipart_upload[0].days_after_initiation == 1
    ])
    error_message = "incomplete multipart uploads must be aborted after a day"
  }
  assert {
    condition     = length([for r in aws_s3_bucket_lifecycle_configuration.uploads.rule : r if startswith(r.id, "expire-") && r.id != "expire-originals"]) == 4
    error_message = "every non-clean verdict must expire after the quarantine retention"
  }
  assert {
    condition     = alltrue([for r in aws_s3_bucket_cors_configuration.uploads[0].cors_rule : toset(r.allowed_methods) == toset(["POST"])])
    error_message = "browsers may only POST uploads to the bucket"
  }
  assert {
    condition     = aws_dynamodb_table.files.ttl[0].attribute_name == "expires_at"
    error_message = "pending records with no upload must expire"
  }
  assert {
    condition     = aws_s3_bucket.uploads.bucket == "acme-dev-uploads-000000000000"
    error_message = "bucket name must be <project>-<env>-uploads-<account>"
  }
  assert {
    condition     = aws_lambda_function.processor.function_name == "acme-dev-processor" && aws_lambda_function.api.function_name == "acme-dev-api"
    error_message = "function names must be <project>-<env>-api and <project>-<env>-processor"
  }
  assert {
    condition     = aws_dynamodb_table.files.name == "acme-dev-files"
    error_message = "table name must be <project>-<env>-files"
  }
}

run "production_requires_jwt_and_protects_data" {
  command = plan

  variables {
    environment         = "prod"
    deletion_protection = true
    jwt_issuer          = "https://auth.example.com/"
    jwt_audience        = ["files-api"]
  }

  assert {
    condition     = length(aws_apigatewayv2_authorizer.jwt) == 1 && aws_apigatewayv2_route.routes["GET /uploads/{id}"].authorization_type == "JWT"
    error_message = "with an issuer every route must require a JWT"
  }
  assert {
    condition     = aws_dynamodb_table.files.deletion_protection_enabled && !aws_s3_bucket.uploads.force_destroy
    error_message = "deletion_protection must protect the table and the bucket"
  }
}

run "roles_carry_the_permissions_boundary_when_given" {
  command = plan

  variables {
    permissions_boundary_arn = "arn:aws:iam::000000000000:policy/acme-ci-boundary"
  }

  assert {
    condition = alltrue([
      for r in [aws_iam_role.api_fn, aws_iam_role.processor, aws_iam_role.textract, aws_iam_role.scanner] :
      r.permissions_boundary == "arn:aws:iam::000000000000:policy/acme-ci-boundary"
    ])
    error_message = "every role must carry the CI permissions boundary"
  }
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    project                   = "Acme_Corp"
    original_retention_days   = 7
    quarantine_retention_days = 30
  }

  expect_failures = [var.project, var.quarantine_retention_days]
}
