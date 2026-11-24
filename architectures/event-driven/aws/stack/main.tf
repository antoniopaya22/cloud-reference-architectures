locals {
  name = "${var.project}-${var.environment}"

  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region
  azs        = slice(data.aws_availability_zones.available.names, 0, 2)

  # EventBridge "source" of every event the outbox relay publishes, e.g. "acme.orders".
  event_source = "${var.project}.orders"

  # The two Lambda consumers. Analytics has no code: EventBridge → Data Firehose → S3 (analytics.tf).
  consumers = toset(["billing", "notifications"])

  # Consumer function timeout; the queue visibility timeout is six times this.
  consumer_timeout = 30
}

data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

data "aws_availability_zones" "available" {
  state = "available"

  # checkov:skip=CKV_AWS_394:Only the first two names are used and the provider returns them sorted, so a new AZ never moves the subnets.
}
