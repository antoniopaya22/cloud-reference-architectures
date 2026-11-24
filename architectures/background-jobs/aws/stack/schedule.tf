# Periodic work: the schedule never runs the job, it only enqueues it, so the job gets the same
# retries, DLQ and scaling as any other. The job_id is the period key: a duplicate send of the same
# run (a scheduler retry) is skipped by the worker's idempotency check.
resource "aws_scheduler_schedule_group" "jobs" {
  name = "${local.name}-jobs"
}

resource "aws_scheduler_schedule" "nightly_report" {
  name                         = "${local.name}-nightly-report"
  group_name                   = aws_scheduler_schedule_group.jobs.name
  description                  = "Enqueues the nightly-report job."
  schedule_expression          = var.schedule_expression
  schedule_expression_timezone = var.schedule_timezone
  state                        = var.schedule_enabled ? "ENABLED" : "DISABLED"
  kms_key_arn                  = aws_kms_key.stack.arn # payload only; the execution role decrypts it (kms:Decrypt)

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_sqs_queue.jobs.arn
    role_arn = aws_iam_role.scheduler.arn
    input = jsonencode({
      job_id = "nightly-report:<aws.scheduler.scheduled-time>" # context attribute, filled in per run
      type   = "nightly-report"
      params = {}
    })

    retry_policy {
      maximum_retry_attempts       = 5
      maximum_event_age_in_seconds = 3600
    }

    # A run that cannot be enqueued lands in the job DLQ, so it never goes missing silently.
    dead_letter_config {
      arn = aws_sqs_queue.dlq.arn
    }
  }
}
