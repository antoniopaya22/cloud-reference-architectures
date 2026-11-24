# Remote state for every stack: one bucket, one key per stack and environment
# (<project>/<case>/<env>.tfstate), native S3 locking (use_lockfile), so no DynamoDB table.
resource "aws_s3_bucket" "state" {
  bucket              = local.state_bucket
  object_lock_enabled = var.object_lock_enabled

  # Every stack's state lives here. To really remove it, delete this block first.
  lifecycle {
    prevent_destroy = true
  }

  # checkov:skip=CKV_AWS_144:Cross-region replication needs a second bucket, key and role; versioning plus the lifecycle below cover accidental overwrites. Add replication if a regional outage must not block deploys.
  # checkov:skip=CKV_AWS_18:Server access logs need a log bucket with its own bootstrap; record S3 data events for this bucket in the organisation CloudTrail instead.
  # checkov:skip=CKV2_AWS_62:Nothing consumes state-change events; Terraform is the only writer.
}

resource "aws_s3_bucket_ownership_controls" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.state.arn
    }
    bucket_key_enabled       = true
    blocked_encryption_types = ["SSE-C"]
  }
}

# Every apply writes a new version; old ones are a recovery point for a while, then expire.
resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"
    filter {}

    noncurrent_version_expiration {
      noncurrent_days = var.noncurrent_version_days
    }
    expiration {
      expired_object_delete_marker = true
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.state]
}

# Optional WORM protection: no state version can be deleted or overwritten in place before the
# retention ends. GOVERNANCE (not COMPLIANCE) so an administrator can still clean up; the apply
# boundary denies s3:BypassGovernanceRetention to CI.
resource "aws_s3_bucket_object_lock_configuration" "state" {
  count  = var.object_lock_enabled ? 1 : 0
  bucket = aws_s3_bucket.state.id

  rule {
    default_retention {
      mode = "GOVERNANCE"
      days = var.object_lock_retention_days
    }
  }

  depends_on = [aws_s3_bucket_versioning.state]
}

data "aws_iam_policy_document" "state_bucket" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.state.arn,
      "${aws_s3_bucket.state.arn}/*",
    ]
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

  # Resource-side copy of the boundary rules, so the protection holds even if a CI role's
  # identity policies change.
  statement {
    sid       = "CiCannotReconfigureStateBucket"
    effect    = "Deny"
    actions   = local.state_bucket_admin_actions
    resources = [aws_s3_bucket.state.arn]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:PrincipalArn"
      values   = local.ci_role_arns
    }
  }

  statement {
    sid    = "CiCannotRewriteHistory"
    effect = "Deny"
    actions = [
      "s3:DeleteObjectVersion",
      "s3:BypassGovernanceRetention",
      "s3:PutObjectRetention",
      "s3:PutObjectLegalHold",
    ]
    resources = ["${aws_s3_bucket.state.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:PrincipalArn"
      values   = local.ci_role_arns
    }
  }

  statement {
    sid       = "CiCannotWriteBootstrapState"
    effect    = "Deny"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.state.arn}/${local.bootstrap_state_prefix}*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:PrincipalArn"
      values   = local.ci_role_arns
    }
  }
}

resource "aws_s3_bucket_policy" "state" {
  bucket = aws_s3_bucket.state.id
  policy = data.aws_iam_policy_document.state_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.state]
}
