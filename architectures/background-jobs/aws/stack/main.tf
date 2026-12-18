locals {
  name = "${var.project}-${var.environment}"

  # AWS recommends a visibility timeout of at least six times the function timeout (plus the batching
  # window), so a message is never handed to a second worker while the first one is still on it.
  visibility_timeout_seconds = 6 * var.worker_timeout_seconds + var.worker_batch_window_seconds

  # Bucket names are global; the account ID keeps them unique without a random suffix.
  results_bucket = "${local.name}-job-results-${data.aws_caller_identity.current.account_id}"
}

data "aws_caller_identity" "current" {}

data "aws_region" "current" {}
