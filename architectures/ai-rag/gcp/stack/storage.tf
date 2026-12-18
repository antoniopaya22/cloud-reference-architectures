# Source documents. Each object carries its ACL as metadata `allowed-groups` (comma-separated group ids);
# objects without it are never indexed. Versioned so an overwrite or delete can be undone for a while.
resource "google_storage_bucket" "docs" {
  name                        = "${local.name}-docs-${local.suffix}"
  location                    = local.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = !var.deletion_protection

  versioning {
    enabled = true
  }

  lifecycle_rule {
    condition {
      days_since_noncurrent_time = var.docs_noncurrent_days
      with_state                 = "ARCHIVED"
    }
    action {
      type = "Delete"
    }
  }

  encryption {
    default_kms_key_name = google_kms_crypto_key.stack.id
  }

  depends_on = [google_kms_crypto_key_iam_member.service_agents]

  # checkov:skip=CKV_GCP_62:Access is recorded by Cloud Audit Logs; enable Data Access logs for storage if you need every read (a usage-log bucket adds nothing here).
}

# Images of the orchestrator and the ingestion job, in a repository of the stack.
resource "google_artifact_registry_repository" "images" {
  repository_id = "${local.name}-images"
  location      = local.region
  format        = "DOCKER"
  description   = "Orchestrator and ingestion images of ${local.name}."

  docker_config {
    immutable_tags = true
  }

  cleanup_policies {
    id     = "keep-recent"
    action = "KEEP"
    most_recent_versions {
      keep_count = 10
    }
  }

  cleanup_policies {
    id     = "delete-old"
    action = "DELETE"
    condition {
      older_than = "7776000s" # 90 days
    }
  }

  # checkov:skip=CKV_GCP_84:Holds application images (code, no data); CMEK here needs the Artifact Registry service agent, which only gcloud beta can create.
}
