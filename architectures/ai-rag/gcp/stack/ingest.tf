# Ingestion: bucket events -> Eventarc -> Workflows -> Cloud Run job with the object as arguments.
# Without arguments the same job re-indexes the whole bucket (initial load, embedding model change).

resource "google_cloud_run_v2_job" "ingest" {
  name                = "${local.name}-ingest"
  location            = local.region
  deletion_protection = var.deletion_protection

  template {
    task_count  = 1
    parallelism = 1

    template {
      service_account = google_service_account.ingest.email
      timeout         = var.ingest_timeout
      max_retries     = 2

      vpc_access {
        egress = "PRIVATE_RANGES_ONLY"
        network_interfaces {
          network    = google_compute_network.main.id
          subnetwork = google_compute_subnetwork.run.id
        }
      }

      containers {
        image = var.ingest_image

        resources {
          limits = {
            cpu    = "1"
            memory = var.ingest_memory
          }
        }

        dynamic "env" {
          for_each = merge(local.common_env, {
            DOCS_BUCKET = google_storage_bucket.docs.name
            DB_USER     = google_sql_user.workloads["ingest"].name
          })
          content {
            name  = env.key
            value = env.value
          }
        }
      }
    }
  }

  lifecycle {
    ignore_changes = [
      template[0].template[0].containers[0].image,
      client,
      client_version,
    ]
  }

  depends_on = [
    google_project_iam_member.model_invoker,
    google_project_iam_member.sql,
    google_storage_bucket_iam_member.ingest_reads_docs,
  ]
}

# One execution per event. skip_polling: the workflow only starts the job, the job's own logs tell the result.
resource "google_workflows_workflow" "ingest" {
  name                    = "${local.name}-ingest"
  region                  = local.region
  description             = "Starts the ingestion job for one changed object of ${google_storage_bucket.docs.name}."
  service_account         = google_service_account.workflow.id
  call_log_level          = "LOG_ERRORS_ONLY"
  execution_history_level = "EXECUTION_HISTORY_BASIC"
  deletion_protection     = false # holds no data; recreated from this file

  source_contents = <<-YAML
    main:
      params: [event]
      steps:
        - run_ingest:
            call: googleapis.run.v2.projects.locations.jobs.run
            args:
              name: ${google_cloud_run_v2_job.ingest.id}
              body:
                overrides:
                  containerOverrides:
                    - args: ["--object", $${event.data.name}, "--event", $${event.type}]
              connector_params:
                skip_polling: true
            result: execution
        - done:
            return: $${execution.metadata.name}
  YAML

  # Google-managed encryption: the workflow carries only bucket and object names, never document content.
}

locals {
  # A versioned bucket reports an overwrite as finalized (new) + archived (old), and a delete as archived.
  # The job checks whether a live object still exists before removing chunks.
  storage_events = {
    finalized       = "google.cloud.storage.object.v1.finalized"
    metadataupdated = "google.cloud.storage.object.v1.metadataUpdated"
    archived        = "google.cloud.storage.object.v1.archived"
    deleted         = "google.cloud.storage.object.v1.deleted"
  }
}

resource "google_eventarc_trigger" "docs" {
  for_each = local.storage_events

  name            = "${local.name}-docs-${each.key}"
  location        = local.region # Cloud Storage triggers live in the bucket's location
  service_account = google_service_account.trigger.email

  matching_criteria {
    attribute = "type"
    value     = each.value
  }
  matching_criteria {
    attribute = "bucket"
    value     = google_storage_bucket.docs.name
  }

  destination {
    workflow = google_workflows_workflow.ingest.id
  }

  depends_on = [
    google_project_iam_member.trigger,
    google_project_iam_member.storage_agent_publishes,
  ]
}
