# Read-only role for `terraform plan` on pull requests.
# Trusted only for: this repository (name and immutable IDs), the pull_request event, and the plan
# workflow file. A pull request can edit that workflow, so the file check is not a security boundary
# here: what keeps a malicious pull request harmless is that the role can only read.
# Pull requests from forks never receive an OIDC token from GitHub.
data "aws_iam_policy_document" "plan_trust" {
  statement {
    sid     = "GitHubPullRequests"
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
      values   = [local.plan_subject]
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
      test     = "StringLike"
      variable = "${local.github_issuer}:job_workflow_ref"
      values   = [local.plan_job_ref]
    }
  }
}

resource "aws_iam_role" "plan" {
  name                 = local.plan_role_name
  description          = "terraform plan from pull requests of ${local.github_repo}"
  assume_role_policy   = data.aws_iam_policy_document.plan_trust.json
  max_session_duration = var.session_duration_seconds
}

resource "aws_iam_role_policy_attachment" "plan" {
  for_each   = toset(var.plan_policy_arns)
  role       = aws_iam_role.plan.name
  policy_arn = each.value
}

# Read every state; write only lock files, so plan can take the lock without being able to change state.
data "aws_iam_policy_document" "plan_state" {
  statement {
    sid       = "ListState"
    actions   = ["s3:ListBucket"]
    resources = [local.state_bucket_arn]
  }
  statement {
    sid       = "ReadState"
    actions   = ["s3:GetObject"]
    resources = ["${local.state_bucket_arn}/*"]
  }
  statement {
    sid       = "LockOnly"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${local.state_bucket_arn}/*.tflock"]
  }
  statement {
    sid       = "StateKey"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey", "kms:DescribeKey"]
    resources = [aws_kms_key.state.arn]
  }
}

resource "aws_iam_role_policy" "plan_state" {
  name   = "terraform-state-read"
  role   = aws_iam_role.plan.id
  policy = data.aws_iam_policy_document.plan_state.json
}
