locals {
  name = "${var.project}-${var.environment}"

  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region

  # Processor timeout: a batch of up to 10 events, each with a few bounded attempts against the third party.
  # The queue's visibility timeout is six times this (AWS guidance for Lambda consumers).
  processor_timeout = 120
}

data "aws_caller_identity" "current" {}

data "aws_region" "current" {}
