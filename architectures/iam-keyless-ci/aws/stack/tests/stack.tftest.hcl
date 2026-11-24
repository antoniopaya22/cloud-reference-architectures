# Runs offline: `terraform test` in stack/ needs no AWS account.
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "000000000000" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_region" {
    defaults = { region = "eu-west-1" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_iam_openid_connect_provider" {
    defaults = { arn = "arn:aws:iam::000000000000:oidc-provider/token.actions.githubusercontent.com" }
  }
  mock_resource "aws_iam_policy" {
    defaults = { arn = "arn:aws:iam::000000000000:policy/acme-ci-apply-boundary" }
  }
}

variables {
  project              = "acme"
  github_owner         = "acme"
  github_repository    = "infra"
  github_owner_id      = "1000001"
  github_repository_id = "2000002"
  apply_policy_arns    = ["arn:aws:iam::aws:policy/PowerUserAccess"]
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = aws_iam_role.plan.name == "acme-ci-plan" && aws_iam_role.apply.name == "acme-ci-apply"
    error_message = "CI roles must be <project>-ci-plan and <project>-ci-apply"
  }
  assert {
    condition     = aws_s3_bucket.state.bucket == "acme-tfstate-000000000000-eu-west-1"
    error_message = "state bucket name must be derived from project, account and region"
  }
}

run "plan_role_is_pull_request_only_and_read_only" {
  command = plan

  assert {
    condition = anytrue([for c in data.aws_iam_policy_document.plan_trust.statement[0].condition :
    c.variable == "token.actions.githubusercontent.com:sub" && c.values == tolist(["repo:acme@1000001/infra@2000002:pull_request"])])
    error_message = "plan role must trust only pull_request tokens with the immutable subject"
  }
  assert {
    condition = anytrue([for c in data.aws_iam_policy_document.plan_trust.statement[0].condition :
    c.variable == "token.actions.githubusercontent.com:job_workflow_ref" && c.values == tolist(["acme/infra/.github/workflows/plan.yml@refs/pull/*"])])
    error_message = "plan role must be limited to the plan workflow file"
  }
  assert {
    condition     = keys(aws_iam_role_policy_attachment.plan) == ["arn:aws:iam::aws:policy/ReadOnlyAccess"]
    error_message = "plan role must only get ReadOnlyAccess by default"
  }
  assert {
    condition = anytrue([for s in data.aws_iam_policy_document.plan_state.statement :
    s.sid == "LockOnly" && s.resources == toset(["arn:aws:s3:::acme-tfstate-000000000000-eu-west-1/*.tflock"])])
    error_message = "plan role may write lock files only"
  }
}

run "apply_role_is_bound_to_branch_environment_and_workflow" {
  command = plan

  assert {
    condition = anytrue([for c in data.aws_iam_policy_document.apply_trust.statement[0].condition :
    c.variable == "token.actions.githubusercontent.com:sub" && c.values == tolist(["repo:acme@1000001/infra@2000002:environment:production"])])
    error_message = "apply role must trust only the production environment subject"
  }
  assert {
    condition = anytrue([for c in data.aws_iam_policy_document.apply_trust.statement[0].condition :
      c.test == "StringEquals" && c.variable == "token.actions.githubusercontent.com:job_workflow_ref"
    && c.values == tolist(["acme/infra/.github/workflows/apply.yml@refs/heads/main"])])
    error_message = "apply role must be pinned to apply.yml on main"
  }
  assert {
    condition = anytrue([for c in data.aws_iam_policy_document.apply_trust.statement[0].condition :
    c.variable == "token.actions.githubusercontent.com:repository_id" && c.values == tolist(["2000002"])])
    error_message = "apply role must check the immutable repository ID"
  }
}

run "apply_role_is_boxed_in_by_its_boundary" {
  command = apply

  assert {
    condition     = aws_iam_role.apply.permissions_boundary == aws_iam_policy.apply_boundary.arn
    error_message = "apply role must carry the permissions boundary"
  }
  assert {
    condition = anytrue([for s in data.aws_iam_policy_document.apply_boundary.statement :
      s.sid == "DenyChangesToCiIdentities" && s.effect == "Deny"
      && contains(s.resources, "arn:aws:iam::000000000000:role/acme-ci-apply")
    && contains(s.resources, "arn:aws:iam::000000000000:oidc-provider/token.actions.githubusercontent.com")])
    error_message = "boundary must deny changes to the CI roles and the OIDC provider"
  }
  assert {
    condition     = anytrue([for s in data.aws_iam_policy_document.apply_boundary.statement : s.sid == "NewPrincipalsCarryThisBoundary"])
    error_message = "boundary must require itself on roles that apply creates"
  }
  assert {
    condition     = anytrue([for s in data.aws_iam_policy_document.apply_boundary.statement : s.sid == "ProtectStateBucket" && contains(s.actions, "s3:DeleteBucket") && contains(s.actions, "s3:PutBucketPolicy")])
    error_message = "boundary must protect the state bucket"
  }
}

run "state_bucket_is_hardened" {
  command = plan

  assert {
    condition     = aws_s3_bucket_versioning.state.versioning_configuration[0].status == "Enabled"
    error_message = "state bucket must be versioned"
  }
  assert {
    condition = alltrue([
      aws_s3_bucket_public_access_block.state.block_public_acls,
      aws_s3_bucket_public_access_block.state.block_public_policy,
      aws_s3_bucket_public_access_block.state.ignore_public_acls,
      aws_s3_bucket_public_access_block.state.restrict_public_buckets,
    ])
    error_message = "public access must be blocked"
  }
  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.state.rule).apply_server_side_encryption_by_default).sse_algorithm == "aws:kms"
    error_message = "state must be encrypted with the dedicated KMS key"
  }
  assert {
    condition     = aws_kms_key.state.enable_key_rotation
    error_message = "the state key must rotate"
  }
  assert {
    condition     = length(aws_s3_bucket_object_lock_configuration.state) == 0
    error_message = "object lock is opt-in"
  }
}

run "object_lock_when_requested" {
  command = plan

  variables {
    object_lock_enabled        = true
    object_lock_retention_days = 30
  }

  assert {
    condition     = aws_s3_bucket.state.object_lock_enabled
    error_message = "bucket must be created with object lock"
  }
  assert {
    condition     = aws_s3_bucket_object_lock_configuration.state[0].rule[0].default_retention[0].mode == "GOVERNANCE"
    error_message = "default retention must be GOVERNANCE"
  }
}

run "reuses_an_existing_oidc_provider" {
  command = plan

  variables {
    create_oidc_provider     = false
    github_immutable_subject = false
  }

  assert {
    condition     = length(aws_iam_openid_connect_provider.github) == 0
    error_message = "must not create a second provider for the same issuer"
  }
  assert {
    condition = anytrue([for c in data.aws_iam_policy_document.plan_trust.statement[0].condition :
    c.variable == "token.actions.githubusercontent.com:sub" && c.values == tolist(["repo:acme/infra:pull_request"])])
    error_message = "name-based subject must be used when immutable subjects are off"
  }
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    project              = "Acme_Corp"
    github_repository_id = "acme/infra"
    apply_policy_arns    = []
  }

  expect_failures = [var.project, var.github_repository_id, var.apply_policy_arns]
}
