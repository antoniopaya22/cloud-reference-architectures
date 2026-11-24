# ── Applied in: management account ────────────────────────────────────────────
# People sign in through IAM Identity Center; there are no IAM users anywhere. The Identity Center
# instance itself is enabled once in the console (it cannot be created by API for an organization).

data "aws_ssoadmin_instances" "this" {}

locals {
  sso_instance_arn  = tolist(data.aws_ssoadmin_instances.this.arns)[0]
  identity_store_id = tolist(data.aws_ssoadmin_instances.this.identity_store_ids)[0]

  permission_sets = {
    Admin = {
      description = "Full access. Short sessions; grant to few people and only where needed."
      policy_arn  = "arn:aws:iam::aws:policy/AdministratorAccess"
      session     = "PT1H"
    }
    PowerUser = {
      description = "Everything except IAM and Organizations: day-to-day engineering."
      policy_arn  = "arn:aws:iam::aws:policy/PowerUserAccess"
      session     = "PT4H"
    }
    ReadOnly = {
      description = "Read configuration and data. Use ViewOnlyAccess instead if data must stay hidden."
      policy_arn  = "arn:aws:iam::aws:policy/ReadOnlyAccess"
      session     = "PT8H"
    }
    Billing = {
      description = "Billing and cost management consoles."
      policy_arn  = "arn:aws:iam::aws:policy/job-function/Billing"
      session     = "PT4H"
    }
  }

  account_ids = merge(
    { management = local.management_account_id },
    { for k, a in aws_organizations_account.member : k => a.id },
  )

  # One assignment per (label, account): label/account => { group, permission set, account key }
  sso_assignments = merge([
    for label, a in var.identity_center_assignments : {
      for acc in a.accounts : "${label}/${acc}" => {
        group          = a.group
        permission_set = a.permission_set
        account        = acc
      }
    }
  ]...)
}

resource "aws_ssoadmin_permission_set" "this" {
  for_each = local.permission_sets

  name             = each.key
  description      = each.value.description
  instance_arn     = local.sso_instance_arn
  session_duration = each.value.session
}

resource "aws_ssoadmin_managed_policy_attachment" "this" {
  for_each = local.permission_sets

  instance_arn       = local.sso_instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.this[each.key].arn
  managed_policy_arn = each.value.policy_arn

  # checkov:skip=CKV_AWS_274:The Admin permission set is meant to grant AdministratorAccess; it is reachable only through Identity Center groups listed in identity_center_assignments, with 1-hour sessions.
}

data "aws_identitystore_group" "assigned" {
  for_each = toset([for a in values(var.identity_center_assignments) : a.group])

  identity_store_id = local.identity_store_id

  alternate_identifier {
    unique_attribute {
      attribute_path  = "DisplayName"
      attribute_value = each.value
    }
  }
}

resource "aws_ssoadmin_account_assignment" "this" {
  for_each = local.sso_assignments

  instance_arn       = local.sso_instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.this[each.value.permission_set].arn
  principal_type     = "GROUP"
  principal_id       = data.aws_identitystore_group.assigned[each.value.group].group_id
  target_type        = "AWS_ACCOUNT"
  target_id          = local.account_ids[each.value.account]

  depends_on = [aws_ssoadmin_managed_policy_attachment.this]
}
