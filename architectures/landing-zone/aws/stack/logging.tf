# Organization trail: created in the management account, written to a bucket and encrypted with a key
# that both live in the log-archive account, where nobody who runs workloads has access.

locals {
  trail_name = "${local.name}-trail"
  # Built from parts so the bucket and key policies can name the trail before it exists.
  trail_arn       = "arn:aws:cloudtrail:${data.aws_region.current.region}:${local.management_account_id}:trail/${local.trail_name}"
  log_bucket_name = "${local.name}-cloudtrail-${local.log_archive_account_id}"
}

# ── Applied in: log-archive account (provider aws.log_archive) ─────────────────

resource "aws_kms_key" "trail" {
  provider = aws.log_archive

  description             = "${local.name} organization CloudTrail"
  enable_key_rotation     = true
  deletion_window_in_days = 30

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "LogArchiveAccountAdministers"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${local.log_archive_account_id}:root" }
        Action    = "kms:*"
        Resource  = "*" # in a key policy "*" means this key
      },
      {
        Sid       = "CloudTrailEncryptsForThisTrail"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "kms:GenerateDataKey*"
        Resource  = "*"
        Condition = {
          StringEquals = { "aws:SourceArn" = local.trail_arn }
          StringLike   = { "kms:EncryptionContext:aws:cloudtrail:arn" = "arn:aws:cloudtrail:*:${local.management_account_id}:trail/*" }
        }
      },
      {
        Sid       = "CloudTrailDescribesKey"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "kms:DescribeKey"
        Resource  = "*"
        Condition = {
          StringEquals = { "aws:SourceArn" = local.trail_arn }
        }
      },
    ]
  })
}

resource "aws_kms_alias" "trail" {
  provider = aws.log_archive

  name          = "alias/${local.name}-cloudtrail"
  target_key_id = aws_kms_key.trail.key_id
}

resource "aws_s3_bucket" "logs" {
  provider = aws.log_archive

  bucket              = local.log_bucket_name
  object_lock_enabled = var.log_object_lock_days > 0

  # checkov:skip=CKV_AWS_18:This is the audit-log bucket; access logs would need yet another bucket and CloudTrail data events cover reads if required.
  # checkov:skip=CKV_AWS_144:Cross-region replication doubles storage cost; add it when a regulation asks for a second region.
  # checkov:skip=CKV2_AWS_62:Nothing consumes object notifications; a SIEM pulling from the bucket would add them.
}

resource "aws_s3_bucket_ownership_controls" "logs" {
  provider = aws.log_archive

  bucket = aws_s3_bucket.logs.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "logs" {
  provider = aws.log_archive

  bucket                  = aws_s3_bucket.logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "logs" {
  provider = aws.log_archive

  bucket = aws_s3_bucket.logs.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "logs" {
  provider = aws.log_archive

  bucket = aws_s3_bucket.logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.trail.arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "logs" {
  provider = aws.log_archive

  bucket = aws_s3_bucket.logs.id

  rule {
    id     = "audit-retention"
    status = "Enabled"
    filter {}

    transition {
      days          = 90
      storage_class = "GLACIER_IR"
    }
    expiration {
      days = var.log_retention_days
    }
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.logs]
}

# Write-once retention. Only possible on a bucket created with Object Lock (log_object_lock_days > 0).
resource "aws_s3_bucket_object_lock_configuration" "logs" {
  count    = var.log_object_lock_days > 0 ? 1 : 0
  provider = aws.log_archive

  bucket = aws_s3_bucket.logs.id
  rule {
    default_retention {
      mode = var.log_object_lock_mode
      days = var.log_object_lock_days
    }
  }

  depends_on = [aws_s3_bucket_versioning.logs]
}

resource "aws_s3_bucket_policy" "logs" {
  provider = aws.log_archive

  bucket = aws_s3_bucket.logs.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "CloudTrailChecksAcl"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:GetBucketAcl"
        Resource  = aws_s3_bucket.logs.arn
        Condition = { StringEquals = { "aws:SourceArn" = local.trail_arn } }
      },
      {
        Sid       = "CloudTrailWritesThisOrganization"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource = [
          "${aws_s3_bucket.logs.arn}/AWSLogs/${local.management_account_id}/*",
          "${aws_s3_bucket.logs.arn}/AWSLogs/${aws_organizations_organization.this.id}/*",
        ]
        Condition = {
          StringEquals = {
            "aws:SourceArn" = local.trail_arn
            "s3:x-amz-acl"  = "bucket-owner-full-control"
          }
        }
      },
      {
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = [aws_s3_bucket.logs.arn, "${aws_s3_bucket.logs.arn}/*"]
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      },
    ]
  })

  depends_on = [aws_s3_bucket_public_access_block.logs]
}

# ── Applied in: management account ────────────────────────────────────────────

resource "aws_cloudtrail" "org" {
  name                          = local.trail_name
  s3_bucket_name                = aws_s3_bucket.logs.id
  kms_key_id                    = aws_kms_key.trail.arn
  is_organization_trail         = true
  is_multi_region_trail         = true
  include_global_service_events = true
  enable_log_file_validation    = true

  depends_on = [aws_s3_bucket_policy.logs, aws_organizations_organization.this]

  # checkov:skip=CKV_AWS_252:No SNS per log file; GuardDuty and Security Hub are the alerting path.
  # checkov:skip=CKV2_AWS_10:CloudWatch Logs delivery would double the ingestion cost; query the bucket with Athena or ship it to a SIEM.
}
