data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  name      = "${var.project}-ci"
  account   = data.aws_caller_identity.current.account_id
  partition = data.aws_partition.current.partition

  # Role and policy ARNs are built from names so the boundary can name the roles it protects
  # without a dependency cycle (the roles reference the boundary).
  plan_role_name = "${local.name}-plan"
  plan_role_arn  = "arn:${local.partition}:iam::${local.account}:role/${local.plan_role_name}"

  apply_role_name = "${local.name}-apply"
  apply_role_arn  = "arn:${local.partition}:iam::${local.account}:role/${local.apply_role_name}"

  boundary_name = "${local.name}-apply-boundary"
  boundary_arn  = "arn:${local.partition}:iam::${local.account}:policy/${local.boundary_name}"

  ci_role_arns = [local.plan_role_arn, local.apply_role_arn]

  state_bucket     = var.state_bucket_name != "" ? var.state_bucket_name : "${var.project}-tfstate-${local.account}-${data.aws_region.current.region}"
  state_bucket_arn = "arn:${local.partition}:s3:::${local.state_bucket}"

  # This stack's own state lives in the bucket it creates; CI must never write it.
  bootstrap_state_prefix = "${var.project}/iam-keyless-ci/"

  # GitHub OIDC claims. `sub` keeps names for readability; the repository and owner IDs are checked
  # as separate claims as well, so a renamed or recreated repository with the same name never matches.
  github_issuer   = "token.actions.githubusercontent.com"
  github_repo     = "${var.github_owner}/${var.github_repository}"
  subject_prefix  = var.github_immutable_subject ? "repo:${var.github_owner}@${var.github_owner_id}/${var.github_repository}@${var.github_repository_id}" : "repo:${local.github_repo}"
  plan_subject    = "${local.subject_prefix}:pull_request"
  apply_subject   = "${local.subject_prefix}:environment:${var.github_environment}"
  plan_job_ref    = "${local.github_repo}/${var.plan_workflow}@refs/pull/*"
  apply_job_ref   = "${local.github_repo}/${var.apply_workflow}@refs/heads/${var.protected_branch}"
  apply_git_ref   = "refs/heads/${var.protected_branch}"
  oidc_provider   = var.create_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : data.aws_iam_openid_connect_provider.github[0].arn
  oidc_issuer_url = "https://${local.github_issuer}"
}

# Bucket settings the CI roles may never change (denied in the boundary and in the bucket policy).
locals {
  state_bucket_admin_actions = [
    "s3:DeleteBucket",
    "s3:PutBucketPolicy",
    "s3:DeleteBucketPolicy",
    "s3:PutBucketVersioning",
    "s3:PutLifecycleConfiguration",
    "s3:PutEncryptionConfiguration",
    "s3:PutBucketPublicAccessBlock",
    "s3:PutBucketOwnershipControls",
    "s3:PutBucketAcl",
    "s3:PutBucketObjectLockConfiguration",
    "s3:PutReplicationConfiguration",
  ]
}
