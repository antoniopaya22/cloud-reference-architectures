locals {
  name = "${var.project}-${var.environment}"
}

data "aws_caller_identity" "current" {}
