# Analytics without code: a rule sends every event's envelope to Data Firehose, which converts it to Parquet,
# partitions it by day and writes it to S3; Athena queries it through a Glue table with partition projection.

locals {
  analytics_bucket = "${local.name}-analytics-${local.account_id}"
  glue_database    = "${replace(local.name, "-", "_")}_events"
}

# --- lake bucket ----------------------------------------------------------------------

resource "aws_s3_bucket" "analytics" {
  bucket        = local.analytics_bucket
  force_destroy = !var.deletion_protection

  # checkov:skip=CKV_AWS_18:Server access logs belong in a central log bucket, which this stack does not own; CloudTrail data events are the alternative.
  # checkov:skip=CKV_AWS_144:Cross-region replication is a DR decision per organisation; the data can be rebuilt from the bus archive within its retention.
  # checkov:skip=CKV2_AWS_62:Nothing reacts to new objects; Athena reads them on demand.
}

resource "aws_s3_bucket_public_access_block" "analytics" {
  bucket                  = aws_s3_bucket.analytics.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "analytics" {
  bucket = aws_s3_bucket.analytics.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_versioning" "analytics" {
  bucket = aws_s3_bucket.analytics.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "analytics" {
  bucket = aws_s3_bucket.analytics.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.stack.arn
    }
    bucket_key_enabled = true # one KMS call per object batch instead of per object
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "analytics" {
  bucket = aws_s3_bucket.analytics.id

  rule {
    id     = "athena-results"
    status = "Enabled"
    filter {
      prefix = "athena-results/"
    }
    expiration {
      days = 30
    }
  }

  rule {
    id     = "housekeeping"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

data "aws_iam_policy_document" "analytics_bucket" {
  statement {
    sid       = "DenyPlainHttp"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.analytics.arn, "${aws_s3_bucket.analytics.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "analytics" {
  bucket = aws_s3_bucket.analytics.id
  policy = data.aws_iam_policy_document.analytics_bucket.json
}

# --- table ------------------------------------------------------------------------------
# The schema Firehose converts to Parquet with, and that Athena reads. Partition projection computes the
# daily partitions, so there is no crawler and no MSCK REPAIR.

resource "aws_glue_catalog_database" "events" {
  name        = local.glue_database
  description = "Events published on ${aws_cloudwatch_event_bus.main.name}"
}

resource "aws_glue_catalog_table" "events" {
  name          = "events"
  database_name = aws_glue_catalog_database.events.name
  table_type    = "EXTERNAL_TABLE"

  parameters = {
    classification                = "parquet"
    "projection.enabled"          = "true"
    "projection.dt.type"          = "date"
    "projection.dt.format"        = "yyyy-MM-dd"
    "projection.dt.range"         = "2026-01-01,NOW"
    "projection.dt.interval"      = "1"
    "projection.dt.interval.unit" = "DAYS"
    "storage.location.template"   = "s3://${aws_s3_bucket.analytics.bucket}/events/dt=$${dt}/"
  }

  partition_keys {
    name = "dt"
    type = "string"
  }

  storage_descriptor {
    location      = "s3://${aws_s3_bucket.analytics.bucket}/events/"
    input_format  = "org.apache.hadoop.hive.ql.io.parquet.MapredParquetInputFormat"
    output_format = "org.apache.hadoop.hive.ql.io.parquet.MapredParquetOutputFormat"

    ser_de_info {
      serialization_library = "org.apache.hadoop.hive.ql.io.parquet.serde.ParquetHiveSerDe"
    }

    # The envelope: every version adds optional fields only, so old files stay readable.
    columns {
      name = "id"
      type = "string"
    }
    columns {
      name = "type"
      type = "string"
    }
    columns {
      name = "version"
      type = "int"
    }
    columns {
      name = "source"
      type = "string"
    }
    columns {
      name = "occurred_at"
      type = "string"
    }
    columns {
      name = "key"
      type = "string"
    }
    columns {
      name = "data"
      type = "struct<order_id:string,customer_id:string,amount_cents:bigint,currency:string>"
    }
  }
}

resource "aws_athena_workgroup" "analytics" {
  name          = "${local.name}-analytics"
  description   = "Queries over ${local.glue_database}.events"
  force_destroy = !var.deletion_protection

  configuration {
    enforce_workgroup_configuration    = true
    publish_cloudwatch_metrics_enabled = true
    bytes_scanned_cutoff_per_query     = 10737418240 # 10 GB: a runaway query cannot scan the whole lake

    result_configuration {
      output_location = "s3://${aws_s3_bucket.analytics.bucket}/athena-results/"
      encryption_configuration {
        encryption_option = "SSE_KMS"
        kms_key_arn       = aws_kms_key.stack.arn
      }
    }
  }
}

# --- Data Firehose ------------------------------------------------------------------------

resource "aws_cloudwatch_log_group" "firehose" {
  name              = "/aws/kinesisfirehose/${local.name}-analytics"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.stack.arn
  # checkov:skip=CKV_AWS_338:Retention is set per environment (log_retention_days); keep a year where audit rules require it.
}

resource "aws_cloudwatch_log_stream" "firehose" {
  name           = "s3-delivery"
  log_group_name = aws_cloudwatch_log_group.firehose.name
}

data "aws_iam_policy_document" "firehose_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["firehose.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "sts:ExternalId"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "firehose" {
  name                 = "${local.name}-analytics-firehose"
  assume_role_policy   = data.aws_iam_policy_document.firehose_assume.json
  permissions_boundary = var.permissions_boundary_arn
}

data "aws_iam_policy_document" "firehose" {
  statement {
    sid = "WriteLake"
    actions = [
      "s3:AbortMultipartUpload",
      "s3:GetBucketLocation",
      "s3:GetObject",
      "s3:ListBucket",
      "s3:ListBucketMultipartUploads",
      "s3:PutObject",
    ]
    resources = [aws_s3_bucket.analytics.arn, "${aws_s3_bucket.analytics.arn}/events/*", "${aws_s3_bucket.analytics.arn}/errors/*"]
  }

  statement {
    sid       = "LakeKey"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = [aws_kms_key.stack.arn]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["s3.${local.region}.amazonaws.com"]
    }
  }

  statement {
    sid     = "ReadTableSchema"
    actions = ["glue:GetTable", "glue:GetTableVersion", "glue:GetTableVersions"]
    resources = [
      "arn:aws:glue:${local.region}:${local.account_id}:catalog",
      "arn:aws:glue:${local.region}:${local.account_id}:database/${aws_glue_catalog_database.events.name}",
      "arn:aws:glue:${local.region}:${local.account_id}:table/${aws_glue_catalog_database.events.name}/${aws_glue_catalog_table.events.name}",
    ]
  }

  statement {
    sid       = "Logs"
    actions   = ["logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.firehose.arn}:*"]
  }
}

resource "aws_iam_role_policy" "firehose" {
  name   = "deliver"
  role   = aws_iam_role.firehose.id
  policy = data.aws_iam_policy_document.firehose.json
}

resource "aws_kinesis_firehose_delivery_stream" "analytics" {
  name        = "${local.name}-analytics"
  destination = "extended_s3"

  server_side_encryption {
    enabled  = true
    key_type = "CUSTOMER_MANAGED_CMK"
    key_arn  = aws_kms_key.stack.arn
  }

  extended_s3_configuration {
    role_arn            = aws_iam_role.firehose.arn
    bucket_arn          = aws_s3_bucket.analytics.arn
    kms_key_arn         = aws_kms_key.stack.arn
    prefix              = "events/dt=!{timestamp:yyyy-MM-dd}/"
    error_output_prefix = "errors/!{firehose:error-output-type}/dt=!{timestamp:yyyy-MM-dd}/"
    buffering_interval  = var.analytics_buffer_seconds
    buffering_size      = 64 # MB, the minimum with format conversion

    data_format_conversion_configuration {
      input_format_configuration {
        deserializer {
          open_x_json_ser_de {}
        }
      }
      output_format_configuration {
        serializer {
          parquet_ser_de {
            compression = "SNAPPY"
          }
        }
      }
      schema_configuration {
        role_arn      = aws_iam_role.firehose.arn
        database_name = aws_glue_catalog_database.events.name
        table_name    = aws_glue_catalog_table.events.name
      }
    }

    cloudwatch_logging_options {
      enabled         = true
      log_group_name  = aws_cloudwatch_log_group.firehose.name
      log_stream_name = aws_cloudwatch_log_stream.firehose.name
    }
  }

  depends_on = [aws_iam_role_policy.firehose]
}

# --- routing: every event from the orders source, envelope only ------------------------------

resource "aws_sqs_queue" "analytics_dlq" {
  name                              = "${local.name}-analytics-dlq"
  message_retention_seconds         = 1209600
  kms_master_key_id                 = aws_kms_key.stack.arn
  kms_data_key_reuse_period_seconds = 300
}

resource "aws_cloudwatch_event_rule" "analytics" {
  name           = "${local.name}-analytics"
  description    = "Every event, every version, to the lake"
  event_bus_name = aws_cloudwatch_event_bus.main.name
  event_pattern  = jsonencode({ source = [local.event_source] })
}

data "aws_iam_policy_document" "events_to_firehose_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "events_to_firehose" {
  name                 = "${local.name}-analytics-events"
  assume_role_policy   = data.aws_iam_policy_document.events_to_firehose_assume.json
  permissions_boundary = var.permissions_boundary_arn
}

data "aws_iam_policy_document" "events_to_firehose" {
  statement {
    actions   = ["firehose:PutRecord", "firehose:PutRecordBatch"]
    resources = [aws_kinesis_firehose_delivery_stream.analytics.arn]
  }
}

resource "aws_iam_role_policy" "events_to_firehose" {
  name   = "put-records"
  role   = aws_iam_role.events_to_firehose.id
  policy = data.aws_iam_policy_document.events_to_firehose.json
}

resource "aws_cloudwatch_event_target" "analytics" {
  event_bus_name = aws_cloudwatch_event_bus.main.name
  rule           = aws_cloudwatch_event_rule.analytics.name
  target_id      = "analytics-firehose"
  arn            = aws_kinesis_firehose_delivery_stream.analytics.arn
  role_arn       = aws_iam_role.events_to_firehose.arn
  input_path     = "$.detail" # the envelope, which is what the Glue table describes

  retry_policy {
    maximum_event_age_in_seconds = 86400
    maximum_retry_attempts       = 185
  }

  dead_letter_config {
    arn = aws_sqs_queue.analytics_dlq.arn
  }
}

data "aws_iam_policy_document" "analytics_dlq" {
  statement {
    sid       = "FromItsRuleOnly"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.analytics_dlq.arn]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [aws_cloudwatch_event_rule.analytics.arn]
    }
  }

  statement {
    sid       = "DenyPlainHttp"
    effect    = "Deny"
    actions   = ["sqs:*"]
    resources = [aws_sqs_queue.analytics_dlq.arn]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_sqs_queue_policy" "analytics_dlq" {
  queue_url = aws_sqs_queue.analytics_dlq.id
  policy    = data.aws_iam_policy_document.analytics_dlq.json
}
