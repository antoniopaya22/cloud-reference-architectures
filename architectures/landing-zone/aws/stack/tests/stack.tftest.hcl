# Runs offline: `terraform test` in stack/ needs no AWS account. One mock per provider configuration,
# each answering with a different account ID so cross-account wiring can be checked.
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "000000000000" }
  }
  mock_data "aws_region" {
    defaults = { region = "eu-west-1" }
  }
  mock_data "aws_ssoadmin_instances" {
    defaults = {
      arns               = ["arn:aws:sso:::instance/ssoins-0000000000000000"]
      identity_store_ids = ["d-0000000000"]
    }
  }
  mock_data "aws_identitystore_group" {
    defaults = { group_id = "9067000000-a1b2c3d4-0000-1111-2222-333344445555" }
  }
  mock_resource "aws_organizations_organization" {
    defaults = {
      id    = "o-abcde12345"
      roots = [{ id = "r-ab12", arn = "arn:aws:organizations::000000000000:root/o-abcde12345/r-ab12", name = "Root", policy_types = [] }]
    }
  }
  # Mocked IDs must still pass the provider's format checks during apply.
  mock_resource "aws_organizations_organizational_unit" {
    defaults = { id = "ou-ab12-00000000" }
  }
  mock_resource "aws_organizations_account" {
    defaults = { id = "333333333333" }
  }
  mock_resource "aws_organizations_policy" {
    defaults = { id = "p-00000000" }
  }
  mock_resource "aws_ssoadmin_permission_set" {
    defaults = { arn = "arn:aws:sso:::permissionSet/ssoins-0000000000000000/ps-0000000000000000" }
  }
}

mock_provider "aws" {
  alias = "log_archive"
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111111111111" }
  }
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:eu-west-1:111111111111:key/00000000-0000-0000-0000-000000000000" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::acme-org-cloudtrail-111111111111" }
  }
}

mock_provider "aws" {
  alias = "security"
  mock_data "aws_caller_identity" {
    defaults = { account_id = "222222222222" }
  }
}

# The accounts the aliased providers authenticate in are the ones the stack creates.
override_resource {
  target = aws_organizations_account.member["log-archive"]
  values = { id = "111111111111" }
}

override_resource {
  target = aws_organizations_account.member["security"]
  values = { id = "222222222222" }
}

# Distinct OU IDs, so placement assertions mean something.
override_resource {
  target = aws_organizations_organizational_unit.top["workloads"]
  values = { id = "ou-ab12-wwwwwwww" }
}

override_resource {
  target = aws_organizations_organizational_unit.top["suspended"]
  values = { id = "ou-ab12-ssssssss" }
}

override_resource {
  target = aws_organizations_organizational_unit.workloads["prod"]
  values = { id = "ou-ab12-pppppppp" }
}

variables {
  project                = "acme"
  environment            = "org"
  region                 = "eu-west-1"
  log_archive_account_id = "111111111111"
  security_account_id    = "222222222222"
  accounts = {
    log-archive   = { email = "aws+log-archive@example.com", ou = "security", monthly_budget_usd = 50 }
    security      = { email = "aws+security@example.com", ou = "security", monthly_budget_usd = 100 }
    workload-prod = { email = "aws+workload-prod@example.com", ou = "prod", monthly_budget_usd = 1000 }
    old-project   = { email = "aws+old-project@example.com", ou = "suspended", monthly_budget_usd = 10 }
  }
  allowed_regions     = ["eu-west-1", "eu-central-1"]
  budget_alert_emails = ["cloud-costs@example.com"]
  identity_center_assignments = {
    admins  = { group = "platform-admins", permission_set = "Admin", accounts = ["management", "security"] }
    finance = { group = "finance", permission_set = "Billing", accounts = ["management"] }
  }
}

run "organization_tree_and_accounts" {
  command = apply

  assert {
    condition     = aws_organizations_organization.this.feature_set == "ALL"
    error_message = "the organization must have all features (SCPs need them)"
  }
  assert {
    condition     = toset(aws_organizations_organization.this.enabled_policy_types) == toset(["SERVICE_CONTROL_POLICY", "TAG_POLICY"])
    error_message = "SCPs and tag policies must be enabled"
  }
  assert {
    condition     = alltrue([for ou in aws_organizations_organizational_unit.workloads : ou.parent_id == aws_organizations_organizational_unit.top["workloads"].id])
    error_message = "Prod and NonProd must sit under Workloads"
  }
  assert {
    condition     = aws_organizations_account.member["workload-prod"].parent_id == aws_organizations_organizational_unit.workloads["prod"].id
    error_message = "an account must be placed in the OU named in its map entry"
  }
  assert {
    condition     = aws_organizations_account.member["workload-prod"].name == "acme-workload-prod"
    error_message = "account names must be <project>-<key>"
  }
}

run "guardrails_attached_where_they_belong" {
  command = apply

  assert {
    condition = toset([for k, a in aws_organizations_policy_attachment.scp : split("/", k)[0] if a.target_id == "r-ab12"]) == toset([
      "deny-leaving-organization", "protect-security-services", "deny-root-user", "region-allow-list",
    ])
    error_message = "the four baseline SCPs must be attached to the root"
  }
  assert {
    condition     = aws_organizations_policy_attachment.scp["deny-all/suspended"].target_id == aws_organizations_organizational_unit.top["suspended"].id
    error_message = "Suspended must get the deny-all SCP"
  }
  assert {
    condition     = jsondecode(aws_organizations_policy.scp["region-allow-list"].content).Statement[0].Condition.StringNotEquals["aws:RequestedRegion"] == ["eu-west-1", "eu-central-1"]
    error_message = "the region SCP must deny everything outside allowed_regions"
  }
  assert {
    condition     = contains(jsondecode(aws_organizations_policy.scp["region-allow-list"].content).Statement[0].NotAction, "iam:*")
    error_message = "global services must be exempt from the region SCP"
  }
  assert {
    condition     = jsondecode(aws_organizations_policy.tags.content).tags.environment.tag_key["@@assign"] == "environment"
    error_message = "the tag policy must pin the repository's tag keys"
  }
}

run "trail_is_organization_wide_and_tamper_evident" {
  command = apply

  assert {
    condition     = aws_cloudtrail.org.is_organization_trail && aws_cloudtrail.org.is_multi_region_trail && aws_cloudtrail.org.enable_log_file_validation
    error_message = "trail must be organization-wide, multi-region and validated"
  }
  assert {
    condition     = aws_cloudtrail.org.kms_key_id == aws_kms_key.trail.arn && aws_kms_key.trail.enable_key_rotation
    error_message = "trail must be encrypted with the rotating log-archive key"
  }
  assert {
    condition     = aws_s3_bucket.logs.bucket == "acme-org-cloudtrail-111111111111"
    error_message = "the bucket must be created in the log-archive account"
  }
  assert {
    condition     = one([for s in jsondecode(aws_s3_bucket_policy.logs.policy).Statement : s.Condition.Bool["aws:SecureTransport"] if s.Sid == "DenyInsecureTransport"]) == "false"
    error_message = "the bucket must refuse requests without TLS"
  }
  assert {
    condition     = !aws_s3_bucket.logs.object_lock_enabled && length(aws_s3_bucket_object_lock_configuration.logs) == 0
    error_message = "object lock is opt-in"
  }
}

run "object_lock_when_requested" {
  command = plan

  variables {
    log_object_lock_days = 365
    log_object_lock_mode = "COMPLIANCE"
  }

  assert {
    condition     = aws_s3_bucket.logs.object_lock_enabled
    error_message = "the bucket must be created with object lock"
  }
  assert {
    condition     = aws_s3_bucket_object_lock_configuration.logs[0].rule[0].default_retention[0].mode == "COMPLIANCE"
    error_message = "default retention must use the requested mode"
  }
}

run "security_account_is_delegated_admin" {
  command = apply

  assert {
    condition     = aws_guardduty_organization_admin_account.security.admin_account_id == "222222222222"
    error_message = "GuardDuty must be administered from the security account"
  }
  assert {
    condition     = aws_securityhub_organization_admin_account.security.admin_account_id == "222222222222"
    error_message = "Security Hub must be administered from the security account"
  }
  assert {
    condition     = aws_guardduty_organization_configuration.this.auto_enable_organization_members == "ALL"
    error_message = "GuardDuty must cover every account, existing and new"
  }
}

run "identity_center_and_budgets" {
  command = apply

  assert {
    condition     = toset(keys(aws_ssoadmin_permission_set.this)) == toset(["Admin", "PowerUser", "ReadOnly", "Billing"])
    error_message = "the four permission sets must exist"
  }
  assert {
    condition     = length(aws_ssoadmin_account_assignment.this) == 3
    error_message = "assignments must expand to one per group and account"
  }
  assert {
    condition     = aws_ssoadmin_account_assignment.this["admins/management"].target_id == "000000000000"
    error_message = "\"management\" must resolve to the management account"
  }
  assert {
    condition     = aws_ssoadmin_permission_set.this["Admin"].session_duration == "PT1H"
    error_message = "admin sessions must be short"
  }
  assert {
    condition     = length(aws_budgets_budget.account) == 4 && one(aws_budgets_budget.account["workload-prod"].cost_filter).values[0] == aws_organizations_account.member["workload-prod"].id
    error_message = "every account must have its own budget filtered on its ID"
  }
}

run "rejects_unknown_ou_and_lock_longer_than_retention" {
  command = plan

  variables {
    accounts = {
      log-archive = { email = "aws+log-archive@example.com", ou = "logs", monthly_budget_usd = 50 }
      security    = { email = "aws+security@example.com", ou = "security", monthly_budget_usd = 100 }
    }
    identity_center_assignments = {}
    log_retention_days          = 365
    log_object_lock_days        = 400
  }

  expect_failures = [var.accounts, var.log_object_lock_days]
}

run "rejects_unknown_permission_set_or_account" {
  command = plan

  variables {
    identity_center_assignments = {
      typo = { group = "engineers", permission_set = "Developer", accounts = ["workload-dev"] }
    }
  }

  expect_failures = [var.identity_center_assignments]
}
