locals {
  name = "${var.project}-${var.environment}"

  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region

  # Same-origin form: the function only accepts posts from the site's own domains when they are known.
  allowed_origins = [for a in var.aliases : "https://${a}"]
}

data "aws_caller_identity" "current" {}

data "aws_region" "current" {}
