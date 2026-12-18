locals {
  name = "${var.project}-${var.environment}"

  # Bucket names are global: the account id keeps them unique and stable.
  bucket_name   = "${local.name}-uploads-${data.aws_caller_identity.current.account_id}"
  upload_prefix = "incoming/"

  # GuardDuty writes this tag on every scanned object; only the clean value opens reads.
  scan_tag   = "GuardDutyMalwareScanStatus"
  clean_scan = "NO_THREATS_FOUND"
  # Verdicts that are not clean: kept unreadable and expired after quarantine_retention_days.
  not_clean_scans = ["THREATS_FOUND", "UNSUPPORTED", "ACCESS_DENIED", "FAILED"]
}

data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

data "aws_partition" "current" {}
