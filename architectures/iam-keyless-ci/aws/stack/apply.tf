# Deploy role for `terraform apply`. Trusted only for: this repository, a job that declares the
# protected GitHub environment, a run on the protected branch, and the apply workflow file as it is on
# that branch (job_workflow_ref pins file and ref together). Everything it may do is capped by the
# permissions boundary in boundary.tf.
data "aws_iam_policy_document" "apply_trust" {
  statement {
    sid     = "GitHubProtectedEnvironment"
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.github_issuer}:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.github_issuer}:sub"
      values   = [local.apply_subject]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.github_issuer}:repository_id"
      values   = [var.github_repository_id]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.github_issuer}:repository_owner_id"
      values   = [var.github_owner_id]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.github_issuer}:ref"
      values   = [local.apply_git_ref]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.github_issuer}:job_workflow_ref"
      values   = [local.apply_job_ref]
    }
  }
}

resource "aws_iam_role" "apply" {
  name                 = local.apply_role_name
  description          = "terraform apply from ${local.github_repo} (${var.protected_branch}, environment ${var.github_environment})"
  assume_role_policy   = data.aws_iam_policy_document.apply_trust.json
  max_session_duration = var.session_duration_seconds
  permissions_boundary = aws_iam_policy.apply_boundary.arn
}

resource "aws_iam_role_policy_attachment" "apply" {
  for_each   = toset(var.apply_policy_arns)
  role       = aws_iam_role.apply.name
  policy_arn = each.value
}

data "aws_iam_policy_document" "apply_state" {
  statement {
    sid       = "ListState"
    actions   = ["s3:ListBucket"]
    resources = [local.state_bucket_arn]
  }
  statement {
    sid       = "ReadWriteState"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${local.state_bucket_arn}/*"]
  }
  statement {
    sid       = "StateKey"
    actions   = ["kms:Decrypt", "kms:Encrypt", "kms:GenerateDataKey", "kms:DescribeKey"]
    resources = [aws_kms_key.state.arn]
  }
}

resource "aws_iam_role_policy" "apply_state" {
  name   = "terraform-state-read-write"
  role   = aws_iam_role.apply.id
  policy = data.aws_iam_policy_document.apply_state.json
}
