# GuardDuty Malware Protection for S3 scans every new object under incoming/ and tags it with the verdict.
# It works without enabling GuardDuty threat detection in the account, and bills per GB scanned.
data "aws_iam_policy_document" "scanner_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["malware-protection-plan.guardduty.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_iam_role" "scanner" {
  name                 = "${local.name}-malware-scan"
  assume_role_policy   = data.aws_iam_policy_document.scanner_assume.json
  permissions_boundary = var.permissions_boundary_arn
}

# The policy AWS documents for the plan's role, limited to this bucket and the stack key.
data "aws_iam_policy_document" "scanner" {
  statement {
    sid       = "ManagedRuleForS3Events"
    actions   = ["events:PutRule", "events:DeleteRule", "events:PutTargets", "events:RemoveTargets"]
    resources = ["arn:${data.aws_partition.current.partition}:events:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:rule/DO-NOT-DELETE-AmazonGuardDutyMalwareProtectionS3*"]
    condition {
      test     = "StringLike"
      variable = "events:ManagedBy"
      values   = ["malware-protection-plan.guardduty.amazonaws.com"]
    }
  }

  statement {
    sid       = "MonitorManagedRule"
    actions   = ["events:DescribeRule", "events:ListTargetsByRule"]
    resources = ["arn:${data.aws_partition.current.partition}:events:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:rule/DO-NOT-DELETE-AmazonGuardDutyMalwareProtectionS3*"]
  }

  statement {
    sid       = "EnableBucketEvents"
    actions   = ["s3:PutBucketNotification", "s3:GetBucketNotification", "s3:ListBucket"]
    resources = [aws_s3_bucket.uploads.arn]
  }

  statement {
    sid       = "ValidationObject"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.uploads.arn}/malware-protection-resource-validation-object"]
  }

  statement {
    sid = "ScanAndTagUploads"
    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion",
      "s3:GetObjectTagging",
      "s3:GetObjectVersionTagging",
      "s3:PutObjectTagging",
      "s3:PutObjectVersionTagging",
    ]
    # Whole bucket, as documented: the plan also reads and tags its validation object at the root.
    resources = ["${aws_s3_bucket.uploads.arn}/*"]
  }

  statement {
    sid       = "DecryptUploads"
    actions   = ["kms:GenerateDataKey", "kms:Decrypt"]
    resources = [aws_kms_key.stack.arn]
    condition {
      test     = "StringLike"
      variable = "kms:ViaService"
      values   = ["s3.${data.aws_region.current.region}.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "scanner" {
  name   = "malware-protection-plan"
  role   = aws_iam_role.scanner.id
  policy = data.aws_iam_policy_document.scanner.json
}

resource "aws_guardduty_malware_protection_plan" "uploads" {
  role = aws_iam_role.scanner.arn

  protected_resource {
    s3_bucket {
      bucket_name     = aws_s3_bucket.uploads.id
      object_prefixes = [local.upload_prefix] # scan only what users upload
    }
  }

  actions {
    tagging {
      status = "ENABLED" # the tag is what the bucket policy gates reads on
    }
  }

  depends_on = [aws_iam_role_policy.scanner, aws_s3_bucket_policy.uploads]
}
