locals {
  name       = "${var.project}-${var.environment}"
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region
  azs        = slice(data.aws_availability_zones.available.names, 0, 2)

  # Model identifiers the code calls and the ARNs IAM allows. A cross-region inference profile is called by its
  # profile id ("eu.<model>"); IAM then needs the profile plus the foundation model in every region it routes to.
  chat_model_invoke_id = var.chat_inference_profile_prefix == null ? var.chat_model_id : "${var.chat_inference_profile_prefix}.${var.chat_model_id}"
  chat_profile_arn     = var.chat_inference_profile_prefix == null ? null : "arn:aws:bedrock:${local.region}:${local.account_id}:inference-profile/${local.chat_model_invoke_id}"
  embedding_model_arn  = "arn:aws:bedrock:${local.region}::foundation-model/${var.embedding_model_id}"

  # PostgreSQL roles the two workloads log in as with IAM authentication (created by src/db/schema.sql).
  db_name        = "rag"
  db_ingest_user = "rag_ingest"
  db_query_user  = "rag_query"

  orchestrator_port = 8080
}

data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

data "aws_availability_zones" "available" {
  state = "available"

  # checkov:skip=CKV_AWS_394:Only the first two names are used and the provider returns them sorted, so a new AZ never moves the subnets.
}
