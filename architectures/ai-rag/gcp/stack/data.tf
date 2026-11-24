# --- Vector store: Cloud SQL for PostgreSQL + pgvector, private IP only, IAM database authentication ---

resource "google_sql_database_instance" "main" {
  name                = "${local.name}-pg"
  region              = local.region
  database_version    = "POSTGRES_18" # needs pgvector >= 0.8 (iterative index scans): check `SELECT extversion FROM pg_extension`
  deletion_protection = var.deletion_protection
  encryption_key_name = google_kms_crypto_key.stack.id

  # checkov:skip=CKV_GCP_6:ssl_mode is ENCRYPTED_ONLY and connector_enforcement is REQUIRED (TLS through the Cloud SQL connector); identity comes from IAM tokens, not client certificates.
  # checkov:skip=CKV2_GCP_13:log_duration logs every statement (and every retrieval); Query Insights already records latency per query.

  # No root_password: the built-in `postgres` user gets no password and nobody logs in with one.
  # The orchestrator, the ingestion job and admins log in with IAM (see users below).

  settings {
    edition                     = "ENTERPRISE"
    tier                        = var.db_tier
    availability_type           = var.db_high_availability ? "REGIONAL" : "ZONAL"
    disk_type                   = "PD_SSD"
    disk_size                   = var.db_disk_size_gb
    disk_autoresize             = true
    deletion_protection_enabled = var.deletion_protection

    # Only the Cloud SQL connectors (language connectors, Auth Proxy) may connect: TLS and IAM checked on every connection.
    connector_enforcement = "REQUIRED"

    ip_configuration {
      ipv4_enabled    = false
      private_network = google_compute_network.main.id
      ssl_mode        = "ENCRYPTED_ONLY"
    }

    backup_configuration {
      enabled                        = true
      start_time                     = "02:00"
      point_in_time_recovery_enabled = true
      transaction_log_retention_days = 7

      backup_retention_settings {
        retained_backups = var.db_backup_retention
      }
    }

    maintenance_window {
      day          = 7
      hour         = 3
      update_track = "stable"
    }

    insights_config {
      query_insights_enabled  = true
      record_application_tags = true
      record_client_address   = false
    }

    database_flags {
      name  = "cloudsql.iam_authentication"
      value = "on"
    }
    database_flags {
      name  = "log_checkpoints"
      value = "on"
    }
    database_flags {
      name  = "log_connections"
      value = "on"
    }
    database_flags {
      name  = "log_disconnections"
      value = "on"
    }
    database_flags {
      name  = "log_lock_waits"
      value = "on"
    }
    database_flags {
      name  = "log_min_error_statement"
      value = "error"
    }
    database_flags {
      name  = "log_hostname"
      value = "on"
    }
    database_flags {
      name  = "log_statement"
      value = "ddl"
    }
    # pgAudit: also run `CREATE EXTENSION pgaudit;` once (src/db/schema.sql does).
    database_flags {
      name  = "cloudsql.enable_pgaudit"
      value = "on"
    }
    database_flags {
      name  = "pgaudit.log"
      value = "ddl,role"
    }
    database_flags {
      name  = "log_temp_files"
      value = "0"
    }
    # Statements are not logged: they carry question embeddings and document text.
    database_flags {
      name  = "log_min_duration_statement"
      value = "-1"
    }
  }

  depends_on = [
    google_service_networking_connection.services,
    google_kms_crypto_key_iam_member.service_agents,
  ]
}

resource "google_sql_database" "rag" {
  name     = "rag"
  instance = google_sql_database_instance.main.name
}

# Each workload logs in as its own service account; the password is a short-lived OAuth token.
# What each may do inside the database (SELECT only for the orchestrator) is granted in src/db/schema.sql.
resource "google_sql_user" "workloads" {
  for_each = {
    orchestrator = google_service_account.orchestrator.email
    ingest       = google_service_account.ingest.email
  }

  name     = trimsuffix(each.value, ".gserviceaccount.com")
  instance = google_sql_database_instance.main.name
  type     = "CLOUD_IAM_SERVICE_ACCOUNT"
}

# People who apply the schema and grants, also through IAM.
resource "google_sql_user" "admins" {
  for_each = toset(var.db_admin_iam_users)

  name           = each.value
  instance       = google_sql_database_instance.main.name
  type           = "CLOUD_IAM_USER"
  database_roles = ["cloudsqlsuperuser"]
}
