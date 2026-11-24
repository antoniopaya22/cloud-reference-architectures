# GuardDuty and Security Hub run organization-wide from the security account (delegated administrator).
# Order matters: the detector / hub exists in the security account, the management account designates
# it, then the security account turns the service on for every member. Both services are regional:
# this covers the provider region; add a provider pair per extra allowed region.

# ── Applied in: security account (provider aws.security) ──────────────────────

resource "aws_guardduty_detector" "security" {
  provider = aws.security

  enable                       = true
  finding_publishing_frequency = "FIFTEEN_MINUTES"
}

resource "aws_securityhub_account" "security" {
  provider = aws.security

  enable_default_standards  = true
  control_finding_generator = "SECURITY_CONTROL"
  auto_enable_controls      = true
}

# ── Applied in: management account ────────────────────────────────────────────
# No detector is created here: auto-enable "ALL" below turns GuardDuty on in every account of the
# organization, the management account included.

resource "aws_guardduty_organization_admin_account" "security" {
  admin_account_id = aws_organizations_account.member[var.security_account_key].id

  depends_on = [aws_organizations_organization.this, aws_guardduty_detector.security]
}

resource "aws_securityhub_account" "management" {
  enable_default_standards = false
}

resource "aws_securityhub_organization_admin_account" "security" {
  admin_account_id = aws_organizations_account.member[var.security_account_key].id

  depends_on = [aws_organizations_organization.this, aws_securityhub_account.management, aws_securityhub_account.security]
}

# ── Applied in: security account (provider aws.security) ──────────────────────

resource "aws_guardduty_organization_configuration" "this" {
  provider = aws.security

  detector_id                      = aws_guardduty_detector.security.id
  auto_enable_organization_members = "ALL"

  depends_on = [aws_guardduty_organization_admin_account.security]
}

resource "aws_securityhub_organization_configuration" "this" {
  provider = aws.security

  auto_enable           = true
  auto_enable_standards = "DEFAULT"

  organization_configuration {
    configuration_type = "LOCAL"
  }

  depends_on = [aws_securityhub_organization_admin_account.security]
}
