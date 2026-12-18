# Ingestion: one Lambda invocation per S3 event. It reads the object and its allowed-groups metadata, chunks
# the text, embeds every chunk with Bedrock and replaces the document's rows in Aurora in one transaction.
# Deleted objects lose their chunks. Runs in the VPC to reach Aurora; Bedrock and S3 through endpoints.

resource "aws_security_group" "ingest" {
  name        = "${local.name}-ingest"
  description = "Ingestion function: outbound to the database and VPC endpoints only"
  vpc_id      = aws_vpc.main.id
}

resource "aws_vpc_security_group_egress_rule" "ingest_to_endpoints" {
  security_group_id            = aws_security_group.ingest.id
  description                  = "Interface VPC endpoints (Bedrock runtime)"
  referenced_security_group_id = aws_security_group.endpoints.id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
}

resource "aws_vpc_security_group_egress_rule" "ingest_to_s3" {
  security_group_id = aws_security_group.ingest.id
  description       = "S3 gateway endpoint (documents)"
  prefix_list_id    = aws_vpc_endpoint.s3.prefix_list_id
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "ingest_to_db" {
  security_group_id            = aws_security_group.ingest.id
  description                  = "PostgreSQL"
  referenced_security_group_id = aws_security_group.db.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_cloudwatch_log_group" "ingest" {
  name              = "/aws/lambda/${local.name}-ingest"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.stack.arn
  # checkov:skip=CKV_AWS_338:Retention is set per environment (log_retention_days); keep a year where audit rules require it.
}

# Events that still fail after Lambda's two automatic retries land here, so no document is silently left out.
resource "aws_sqs_queue" "ingest_dlq" {
  name                              = "${local.name}-ingest-dlq"
  message_retention_seconds         = 1209600 # 14 days
  kms_master_key_id                 = aws_kms_key.stack.arn
  kms_data_key_reuse_period_seconds = 3600
}

resource "aws_lambda_function" "ingest" {
  function_name = "${local.name}-ingest"
  role          = aws_iam_role.ingest.arn
  package_type  = "Image"
  image_uri     = local.ingest_image
  architectures = ["arm64"]
  memory_size   = var.ingest_memory_mb
  timeout       = 300

  reserved_concurrent_executions = var.ingest_reserved_concurrency

  vpc_config {
    subnet_ids         = aws_subnet.private[*].id
    security_group_ids = [aws_security_group.ingest.id]
  }

  environment {
    variables = {
      DB_HOST             = aws_rds_cluster.main.endpoint
      DB_PORT             = "5432"
      DB_NAME             = local.db_name
      DB_USER             = local.db_ingest_user
      EMBEDDING_MODEL     = var.embedding_model_id
      EMBEDDING_DIM       = tostring(var.embedding_dimensions)
      ACL_METADATA_KEY    = "allowed-groups"
      CHUNK_SIZE_CHARS    = "1000"
      CHUNK_OVERLAP_CHARS = "150"
    }
  }

  dead_letter_config {
    target_arn = aws_sqs_queue.ingest_dlq.arn
  }

  logging_config {
    log_format = "JSON"
    log_group  = aws_cloudwatch_log_group.ingest.name
  }

  tracing_config {
    mode = "Active"
  }

  depends_on = [aws_iam_role_policy.ingest, aws_ecr_repository_policy.ingest]

  # checkov:skip=CKV_AWS_173:Environment holds endpoints and model ids only, no secrets; AWS-managed encryption applies.
  # checkov:skip=CKV_AWS_272:Code signing applies to zip packages; this function is a container image (sign and verify images in your pipeline instead).
}

resource "aws_lambda_permission" "docs_bucket" {
  statement_id   = "AllowInvokeFromDocsBucket"
  action         = "lambda:InvokeFunction"
  function_name  = aws_lambda_function.ingest.function_name
  principal      = "s3.amazonaws.com"
  source_arn     = aws_s3_bucket.docs.arn
  source_account = local.account_id
}
