# One bucket, gated by GuardDuty's tag: uploads land in incoming/<tenant>/<file-id>; GuardDuty scans and tags
# them; the bucket policy lets nobody read an object unless the tag says NO_THREATS_FOUND. Quarantine is the
# same object, tagged THREATS_FOUND: unreadable, and expired by the lifecycle rules below.
resource "aws_s3_bucket" "uploads" {
  bucket        = local.bucket_name
  force_destroy = !var.deletion_protection # dev can be torn down with its objects; prod cannot

  # checkov:skip=CKV_AWS_18:Server access logs need a log bucket of their own; record S3 data events for this bucket in the organisation CloudTrail instead.
  # checkov:skip=CKV_AWS_144:Originals are short-lived inputs (expired by lifecycle) and the extracted text lives in DynamoDB; cross-region replication doubles storage and scanning for nothing.
  # checkov:skip=CKV2_AWS_62:GuardDuty enables EventBridge notifications on the bucket itself; the processor must start from its verdict, never from object-created notifications.
}

resource "aws_s3_bucket_ownership_controls" "uploads" {
  bucket = aws_s3_bucket.uploads.id
  rule {
    object_ownership = "BucketOwnerEnforced" # no ACLs
  }
}

resource "aws_s3_bucket_public_access_block" "uploads" {
  bucket                  = aws_s3_bucket.uploads.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Versioning keeps (key, version) unique per upload: the processor and Textract read exactly the scanned version.
resource "aws_s3_bucket_versioning" "uploads" {
  bucket = aws_s3_bucket.uploads.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "uploads" {
  bucket = aws_s3_bucket.uploads.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.stack.arn
    }
    bucket_key_enabled = true # one KMS call per bucket key, not per object
  }
}

# Browsers post the file straight to S3 with the presigned POST the API returns.
resource "aws_s3_bucket_cors_configuration" "uploads" {
  count  = length(var.cors_allowed_origins) > 0 ? 1 : 0
  bucket = aws_s3_bucket.uploads.id

  cors_rule {
    allowed_origins = var.cors_allowed_origins
    allowed_methods = ["POST"]
    allowed_headers = ["*"]
    expose_headers  = ["ETag", "Location"]
    max_age_seconds = 3600
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "uploads" {
  bucket = aws_s3_bucket.uploads.id

  # Parts of abandoned multipart uploads are billed but invisible.
  rule {
    id     = "abort-incomplete-multipart"
    status = "Enabled"
    filter {}
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }

  # Anything that never got a clean verdict (malware, unsupported, failed scans) leaves after a short time.
  dynamic "rule" {
    for_each = toset(local.not_clean_scans)
    content {
      id     = "expire-${lower(replace(rule.value, "_", "-"))}"
      status = "Enabled"
      filter {
        and {
          prefix = local.upload_prefix
          tags   = { (local.scan_tag) = rule.value }
        }
      }
      expiration {
        days = var.quarantine_retention_days
      }
    }
  }

  # Originals: the extracted text is in DynamoDB, the file itself is kept only as long as you need it.
  rule {
    id     = "expire-originals"
    status = "Enabled"
    filter {
      prefix = local.upload_prefix
    }
    expiration {
      days = var.original_retention_days
    }
    noncurrent_version_expiration {
      noncurrent_days = 1
    }
  }

  rule {
    id     = "remove-expired-delete-markers"
    status = "Enabled"
    filter {
      prefix = local.upload_prefix
    }
    expiration {
      expired_object_delete_marker = true
    }
  }

  depends_on = [aws_s3_bucket_versioning.uploads]
}

data "aws_iam_policy_document" "uploads" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.uploads.arn, "${aws_s3_bucket.uploads.arn}/*"]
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

  # The gate: no one but the scanner reads an upload until GuardDuty tagged it clean. Untagged objects
  # (not scanned yet) are denied too, because a missing tag never equals NO_THREATS_FOUND.
  statement {
    sid       = "DenyReadsUnlessScannedClean"
    effect    = "Deny"
    actions   = ["s3:GetObject", "s3:GetObjectVersion"]
    resources = ["${aws_s3_bucket.uploads.arn}/${local.upload_prefix}*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "StringNotEquals"
      variable = "s3:ExistingObjectTag/${local.scan_tag}"
      values   = [local.clean_scan]
    }
    condition {
      test     = "ArnNotEquals"
      variable = "aws:PrincipalArn"
      values   = [aws_iam_role.scanner.arn]
    }
  }

  # Tags decide access, so only GuardDuty may write them (this also blocks uploads that try to set tags).
  statement {
    sid    = "DenyTaggingExceptScanner"
    effect = "Deny"
    actions = [
      "s3:PutObjectTagging",
      "s3:PutObjectVersionTagging",
      "s3:DeleteObjectTagging",
      "s3:DeleteObjectVersionTagging",
    ]
    resources = ["${aws_s3_bucket.uploads.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "ArnNotEquals"
      variable = "aws:PrincipalArn"
      values   = [aws_iam_role.scanner.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "uploads" {
  bucket = aws_s3_bucket.uploads.id
  policy = data.aws_iam_policy_document.uploads.json

  depends_on = [aws_s3_bucket_public_access_block.uploads]
}
