# Where each part of the landing zone is applied
#
#   aws (default, passed in by the root) → management account: organization, OUs, accounts, SCPs,
#                                          tag policy, organization trail, delegated-admin designations,
#                                          Identity Center, budgets.
#   aws.log_archive (below)              → log-archive account: trail bucket and its KMS key.
#   aws.security    (below)              → security account: GuardDuty and Security Hub organization settings.
#
# The two member-account providers are configured here rather than passed in with configuration_aliases:
# Terraform cannot validate or test a module that only declares aliases, and the repository's gates validate
# every stack on its own. They reach the member accounts by assuming the role Organizations creates in each
# account and trusts from the management account, so the root only ever holds management-account credentials.

provider "aws" {
  alias               = "log_archive"
  region              = var.region
  allowed_account_ids = [var.log_archive_account_id]

  assume_role {
    role_arn     = "arn:aws:iam::${var.log_archive_account_id}:role/${var.member_role_name}"
    session_name = "terraform-landing-zone"
  }

  default_tags {
    tags = var.tags
  }
}

provider "aws" {
  alias               = "security"
  region              = var.region
  allowed_account_ids = [var.security_account_id]

  assume_role {
    role_arn     = "arn:aws:iam::${var.security_account_id}:role/${var.member_role_name}"
    session_name = "terraform-landing-zone"
  }

  default_tags {
    tags = var.tags
  }
}
