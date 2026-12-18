# The scheduler never runs a job: it only publishes a message, so periodic work gets the same retries,
# dead-lettering and scaling as everything else. The worker derives the job id from the publish date
# ("nightly-report:2026-11-24"), so a duplicate trigger on the same day is a no-op.
# Cloud Scheduler publishes as its own service agent (roles/cloudscheduler.serviceAgent includes
# pubsub.topics.publish), so the job needs no identity of its own.
resource "google_cloud_scheduler_job" "periodic" {
  name        = "${local.name}-${var.scheduled_job_type}"
  description = "Enqueues the ${var.scheduled_job_type} job (${local.name})."
  region      = var.region
  schedule    = var.schedule
  time_zone   = var.schedule_time_zone

  pubsub_target {
    topic_name = google_pubsub_topic.jobs.id
    data       = base64encode(jsonencode({ type = var.scheduled_job_type, params = {} }))
    attributes = { source = "cloud-scheduler" }
  }

  retry_config {
    retry_count          = 3
    min_backoff_duration = "30s"
    max_backoff_duration = "600s"
    max_doublings        = 3
  }

  depends_on = [google_project_service.apis]
}
