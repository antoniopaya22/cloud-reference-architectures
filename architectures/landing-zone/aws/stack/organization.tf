# ── Applied in: management account ────────────────────────────────────────────
# The organization, its OU tree and the member accounts. Only the management account can do this.

resource "aws_organizations_organization" "this" {
  feature_set = "ALL"

  enabled_policy_types = ["SERVICE_CONTROL_POLICY", "TAG_POLICY"]

  # Trusted access for the services this stack runs organization-wide.
  aws_service_access_principals = [
    "cloudtrail.amazonaws.com",
    "config.amazonaws.com",
    "guardduty.amazonaws.com",
    "malware-protection.guardduty.amazonaws.com",
    "securityhub.amazonaws.com",
    "sso.amazonaws.com",
    "iam.amazonaws.com",
  ]
}

locals {
  root_id = aws_organizations_organization.this.roots[0].id

  top_level_ous = {
    security       = "Security"
    infrastructure = "Infrastructure"
    workloads      = "Workloads"
    sandbox        = "Sandbox"
    suspended      = "Suspended"
  }
  workload_ous = {
    prod    = "Prod"
    nonprod = "NonProd"
  }

  ou_ids = merge(
    { for k, ou in aws_organizations_organizational_unit.top : k => ou.id },
    { for k, ou in aws_organizations_organizational_unit.workloads : k => ou.id },
  )
}

resource "aws_organizations_organizational_unit" "top" {
  for_each = local.top_level_ous

  name      = each.value
  parent_id = local.root_id
}

resource "aws_organizations_organizational_unit" "workloads" {
  for_each = local.workload_ous

  name      = each.value
  parent_id = aws_organizations_organizational_unit.top["workloads"].id
}

resource "aws_organizations_account" "member" {
  for_each = var.accounts

  name      = "${var.project}-${each.key}"
  email     = each.value.email
  parent_id = local.ou_ids[each.value.ou]

  # Created by Organizations in every new account, trusted by the management account.
  # The aliased providers assume it; Identity Center is how people get in.
  role_name = var.member_role_name

  # Needed for the Billing permission set to open the billing console in member accounts.
  iam_user_access_to_billing = "ALLOW"

  # Removing an account from the map moves nothing and closes nothing: move it to Suspended first,
  # close it by hand, then remove it from the map.
  close_on_deletion = false

  lifecycle {
    # Organizations does not return these after creation; changing them would replace the account.
    ignore_changes = [role_name, iam_user_access_to_billing]
  }
}

# Centralised root access: member accounts are created without root credentials, and the management
# account can perform the few root-only tasks (sts:AssumeRoot) without a root password anywhere.
resource "aws_iam_organizations_features" "root_access" {
  enabled_features = ["RootCredentialsManagement", "RootSessions"]

  depends_on = [aws_organizations_organization.this]
}
