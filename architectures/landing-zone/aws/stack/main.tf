locals {
  name = "${var.project}-${var.environment}"

  management_account_id  = data.aws_caller_identity.management.account_id
  log_archive_account_id = data.aws_caller_identity.log_archive.account_id
  security_account_id    = data.aws_caller_identity.security.account_id
}

# One identity per provider: proves which account each part of the stack is applied in.
data "aws_caller_identity" "management" {}

data "aws_caller_identity" "log_archive" {
  provider = aws.log_archive
}

data "aws_caller_identity" "security" {
  provider = aws.security
}

data "aws_region" "current" {}

# The aliased providers assume a role in accounts this stack creates, so their IDs are inputs of the root.
# If they drift from the accounts actually created, plan warns before anything lands in the wrong account.
check "delegated_providers_point_at_created_accounts" {
  assert {
    condition     = local.log_archive_account_id == aws_organizations_account.member[var.log_archive_account_key].id
    error_message = "provider aws.log_archive is not authenticated in the '${var.log_archive_account_key}' account created by this stack."
  }
  assert {
    condition     = local.security_account_id == aws_organizations_account.member[var.security_account_key].id
    error_message = "provider aws.security is not authenticated in the '${var.security_account_key}' account created by this stack."
  }
}
