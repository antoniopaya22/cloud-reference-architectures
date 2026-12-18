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
  # Resources whose ARN or address another resource validates or interpolates when the mock is applied.
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::000000000000:role/mock" }
  }
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:eu-west-1:000000000000:key/mock" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:eu-west-1:000000000000:log-group:mock" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::acme-dev-docs-000000000000" }
  }
  mock_resource "aws_sqs_queue" {
    defaults = { arn = "arn:aws:sqs:eu-west-1:000000000000:mock" }
  }
  mock_resource "aws_lambda_function" {
    defaults = { arn = "arn:aws:lambda:eu-west-1:000000000000:function:mock" }
  }
  mock_resource "aws_ecr_repository" {
    defaults = {
      arn            = "arn:aws:ecr:eu-west-1:000000000000:repository/mock"
      repository_url = "000000000000.dkr.ecr.eu-west-1.amazonaws.com/mock"
    }
  }
  mock_resource "aws_bedrock_guardrail" {
    defaults = {
      guardrail_arn = "arn:aws:bedrock:eu-west-1:000000000000:guardrail/mock"
      guardrail_id  = "mock"
    }
  }
  mock_resource "aws_bedrock_guardrail_version" {
    defaults = { version = "1" }
  }
  mock_resource "aws_service_discovery_service" {
    defaults = { arn = "arn:aws:servicediscovery:eu-west-1:000000000000:service/srv-mock" }
  }
  mock_resource "aws_rds_cluster" {
    defaults = {
      arn                 = "arn:aws:rds:eu-west-1:000000000000:cluster:acme-dev-db"
      endpoint            = "db.example.internal"
      cluster_resource_id = "cluster-MOCK"
      master_user_secret  = [{ kms_key_id = "mock", secret_arn = "arn:aws:secretsmanager:eu-west-1:000000000000:secret:mock", secret_status = "active" }]
    }
  }
}

variables {
  project      = "acme"
  environment  = "dev"
  jwt_issuer   = "https://login.example.com/"
  jwt_audience = ["rag-assistant"]
}

run "names_and_private_network" {
  command = plan

  assert {
    condition     = aws_ecs_cluster.main.name == "acme-dev" && aws_rds_cluster.main.cluster_identifier == "acme-dev-db"
    error_message = "names must be <project>-<env>[-piece]"
  }
  assert {
    condition     = aws_s3_bucket.docs.bucket == "acme-dev-docs-000000000000"
    error_message = "documents bucket must be <project>-<env>-docs-<account>"
  }
  assert {
    condition     = alltrue([for i in aws_rds_cluster_instance.main : i.publicly_accessible == false])
    error_message = "the vector store must not be publicly accessible"
  }
  assert {
    condition     = one(aws_ecs_service.orchestrator.network_configuration).assign_public_ip == false
    error_message = "orchestrator tasks must not get a public IP"
  }
  assert {
    condition     = toset(keys(aws_vpc_security_group_ingress_rule.db)) == toset(["orchestrator", "ingest"])
    error_message = "only the orchestrator and ingestion may reach the database"
  }
  assert {
    condition     = contains(keys(aws_vpc_endpoint.interface), "bedrock-runtime")
    error_message = "Bedrock must be reached through a VPC endpoint"
  }
}

run "api_requires_a_token_and_owns_the_caller_headers" {
  command = plan

  assert {
    condition     = aws_apigatewayv2_route.ask.authorization_type == "JWT"
    error_message = "POST /ask must require a validated JWT"
  }
  assert {
    condition     = aws_apigatewayv2_integration.orchestrator.request_parameters["overwrite:header.x-caller-groups"] == "$context.authorizer.claims.groups"
    error_message = "the groups header must be overwritten with the validated claim, never passed through from the client"
  }
  assert {
    condition     = aws_apigatewayv2_integration.orchestrator.connection_type == "VPC_LINK"
    error_message = "the orchestrator must only be reachable through the VPC link"
  }
  assert {
    condition     = !strcontains(aws_apigatewayv2_stage.default.access_log_settings[0].format, "requestBody")
    error_message = "access logs must not record request bodies"
  }
}

run "identities_are_least_privilege" {
  command = apply

  # Orchestrator: no access to the documents, chat model only through the inference profile, read-only DB role.
  assert {
    condition     = !anytrue(flatten([for s in data.aws_iam_policy_document.orchestrator.statement : [for a in s.actions : startswith(a, "s3:")]]))
    error_message = "the orchestrator must not read the documents bucket"
  }
  assert {
    condition     = one([for s in data.aws_iam_policy_document.orchestrator.statement : s.resources if s.sid == "ChatModel"]) == toset(["arn:aws:bedrock:eu-west-1:000000000000:inference-profile/eu.anthropic.claude-opus-5-5"])
    error_message = "the chat model must be scoped to its inference profile"
  }
  assert {
    condition     = one([for s in data.aws_iam_policy_document.orchestrator.statement : s.resources if s.sid == "ReadVectors"]) == toset(["arn:aws:rds-db:eu-west-1:000000000000:dbuser:cluster-MOCK/rag_query"])
    error_message = "the orchestrator must log in as the read-only rag_query role"
  }
  # Ingestion: documents + embedding model + write role, nothing else from Bedrock.
  assert {
    condition     = toset(flatten([for s in data.aws_iam_policy_document.ingest.statement : s.resources if contains(s.actions, "bedrock:InvokeModel")])) == toset(["arn:aws:bedrock:eu-west-1::foundation-model/amazon.titan-embed-text-v2:0"])
    error_message = "ingestion may only invoke the embedding model"
  }
  assert {
    condition     = !anytrue(flatten([for s in data.aws_iam_policy_document.ingest.statement : [for a in s.actions : a == "bedrock:ApplyGuardrail" || a == "s3:PutObject"]]))
    error_message = "ingestion must not apply guardrails or write documents"
  }
  assert {
    condition     = aws_ecs_task_definition.orchestrator.task_role_arn != null && aws_ecs_task_definition.orchestrator.task_role_arn == aws_iam_role.orchestrator.arn
    error_message = "the orchestrator code runs as its own task role"
  }
  assert {
    condition     = !anytrue([for e in jsondecode(aws_ecs_task_definition.orchestrator.container_definitions)[0].environment : can(regex("(?i)(password|secret|api_?key)", e.name))])
    error_message = "no credential may be passed as an environment variable"
  }
}

run "everything_is_encrypted_with_the_stack_key" {
  command = apply

  assert {
    condition     = aws_kms_key.stack.enable_key_rotation
    error_message = "the stack key must rotate"
  }
  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.docs.rule).apply_server_side_encryption_by_default).kms_master_key_id == aws_kms_key.stack.arn
    error_message = "documents must be encrypted with the stack key"
  }
  assert {
    condition     = aws_rds_cluster.main.storage_encrypted && aws_rds_cluster.main.kms_key_id == aws_kms_key.stack.arn
    error_message = "vectors must be encrypted with the stack key"
  }
  assert {
    condition     = aws_bedrock_guardrail.main.kms_key_arn == aws_kms_key.stack.arn
    error_message = "the guardrail must be encrypted with the stack key"
  }
  assert {
    condition     = aws_rds_cluster.main.iam_database_authentication_enabled && aws_rds_cluster.main.manage_master_user_password && aws_rds_cluster.main.master_password == null
    error_message = "IAM database auth on, master password managed by RDS and never in Terraform"
  }
  assert {
    condition     = one([for p in aws_rds_cluster_parameter_group.main.parameter : p.value if p.name == "rds.force_ssl"]) == "1"
    error_message = "the database must require TLS"
  }
}

run "guardrail_screens_input_output_and_grounding" {
  command = plan

  assert {
    condition     = one([for f in aws_bedrock_guardrail.main.content_policy_config[0].filters_config : f.input_strength if f.type == "PROMPT_ATTACK"]) == "HIGH"
    error_message = "prompt attacks must be filtered on input"
  }
  assert {
    condition     = one([for f in aws_bedrock_guardrail.main.contextual_grounding_policy_config[0].filters_config : f.threshold if f.type == "GROUNDING"]) == 0.7
    error_message = "answers must be checked for grounding in the retrieved chunks"
  }
  assert {
    condition     = length(aws_bedrock_guardrail.main.sensitive_information_policy_config[0].pii_entities_config) > 0
    error_message = "the guardrail must handle personal data"
  }
}

run "prompt_logging_is_opt_in" {
  command = plan

  assert {
    condition     = length(aws_bedrock_model_invocation_logging_configuration.main) == 0
    error_message = "Bedrock invocation logging must be off by default"
  }
  assert {
    condition     = one([for e in jsondecode(aws_ecs_task_definition.orchestrator.container_definitions)[0].environment : e.value if e.name == "LOG_PROMPTS"]) == "false"
    error_message = "the orchestrator must not record prompts by default"
  }
}

run "roles_carry_the_permissions_boundary_when_given" {
  command = plan

  variables {
    log_prompts              = true
    permissions_boundary_arn = "arn:aws:iam::000000000000:policy/acme-ci-boundary"
  }

  assert {
    condition = alltrue([
      for r in concat([aws_iam_role.execution, aws_iam_role.orchestrator, aws_iam_role.ingest, aws_iam_role.flow], aws_iam_role.invocation_logging) :
      r.permissions_boundary == "arn:aws:iam::000000000000:policy/acme-ci-boundary"
    ])
    error_message = "every role must carry the CI permissions boundary"
  }
  assert {
    condition     = length(aws_bedrock_model_invocation_logging_configuration.main) == 1
    error_message = "log_prompts = true turns on invocation logging"
  }
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    project                       = "Acme_Corp"
    chat_inference_profile_prefix = "mars"
    jwt_issuer                    = "http://login.example.com/"
  }

  expect_failures = [var.project, var.chat_inference_profile_prefix, var.jwt_issuer]
}
