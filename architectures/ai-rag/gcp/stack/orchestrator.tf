# The orchestrator: Cloud Run, own service account, Direct VPC egress to Cloud SQL. Only the principals
# in invoker_members (the authenticated front end) may call it: Google's front end checks the IAM
# identity before a request reaches the container, so the caller-groups header can only come from them.
resource "google_cloud_run_v2_service" "orchestrator" {
  name                = "${local.name}-orchestrator"
  location            = local.region
  ingress             = var.orchestrator_ingress
  deletion_protection = var.deletion_protection

  template {
    service_account                  = google_service_account.orchestrator.email
    max_instance_request_concurrency = 20
    timeout                          = "60s" # one question: two guardrail calls, one embedding, one query, one generation

    scaling {
      min_instance_count = var.orchestrator_min_instances
      max_instance_count = var.orchestrator_max_instances
    }

    vpc_access {
      # Only private ranges (Cloud SQL) go through the VPC; Vertex AI and Model Armor use Cloud Run's own egress.
      egress = "PRIVATE_RANGES_ONLY"
      network_interfaces {
        network    = google_compute_network.main.id
        subnetwork = google_compute_subnetwork.run.id
      }
    }

    containers {
      image = var.orchestrator_image

      ports {
        container_port = 8080
      }

      resources {
        limits = {
          cpu    = var.orchestrator_cpu
          memory = var.orchestrator_memory
        }
        cpu_idle          = true
        startup_cpu_boost = true
      }

      # Settings only: no keys. Vertex AI, Model Armor, Cloud SQL and Cloud Trace all use the service account.
      dynamic "env" {
        for_each = merge(local.common_env, {
          TOP_K                = tostring(var.top_k)
          LOG_PROMPTS          = tostring(var.log_prompts)
          CHAT_MODEL           = var.chat_model
          CALLER_GROUPS_HEADER = var.caller_groups_header
          MODEL_ARMOR_TEMPLATE = google_model_armor_template.rag.id
          MODEL_ARMOR_LOCATION = local.model_armor_location
          DB_USER              = google_sql_user.workloads["orchestrator"].name
        })
        content {
          name  = env.key
          value = env.value
        }
      }
    }
  }

  lifecycle {
    # CI deploys new images with `gcloud run deploy`; Terraform must not roll them back.
    ignore_changes = [
      template[0].containers[0].image,
      client,
      client_version,
    ]
  }

  depends_on = [
    google_project_iam_member.model_invoker,
    google_project_iam_member.sql,
  ]
}

locals {
  # Settings shared by the orchestrator and the ingestion job.
  common_env = {
    GOOGLE_CLOUD_PROJECT        = local.project_id
    VERTEX_LOCATION             = local.vertex_location
    EMBEDDING_MODEL             = var.embedding_model
    EMBEDDING_DIM               = tostring(var.embedding_dim)
    DB_INSTANCE_CONNECTION_NAME = google_sql_database_instance.main.connection_name
    DB_NAME                     = google_sql_database.rag.name
  }
}

resource "google_cloud_run_v2_service_iam_member" "invokers" {
  for_each = toset(var.invoker_members)

  name     = google_cloud_run_v2_service.orchestrator.name
  location = google_cloud_run_v2_service.orchestrator.location
  role     = "roles/run.invoker"
  member   = each.value
}
