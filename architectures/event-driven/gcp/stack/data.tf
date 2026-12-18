# --- PostgreSQL: the orders table and the outbox, in the same database -------------------------------
# Private IP only, TLS only, IAM database authentication, encrypted with the stack key.

resource "google_sql_database_instance" "main" {
  name                = "${local.name}-pg"
  region              = var.region
  database_version    = "POSTGRES_18"
  deletion_protection = var.deletion_protection
  encryption_key_name = google_kms_crypto_key.stack.id

  # checkov:skip=CKV_GCP_6:ssl_mode is ENCRYPTED_ONLY (TLS required). Client certificates are not required because identity comes from IAM tokens through the Cloud SQL connector.
  # checkov:skip=CKV2_GCP_13:log_duration logs every statement; the relay polls every second in prod, and Query Insights already records latency per query.

  # No root_password: the built-in `postgres` user gets no password. The orders function, the relay and
  # people log in with IAM, so there is no database password anywhere.

  settings {
    edition                     = "ENTERPRISE"
    tier                        = var.db_tier
    availability_type           = var.db_high_availability ? "REGIONAL" : "ZONAL"
    disk_type                   = "PD_SSD"
    disk_size                   = var.db_disk_size_gb
    disk_autoresize             = true
    deletion_protection_enabled = var.deletion_protection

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
    # pgAudit: also run `CREATE EXTENSION pgaudit;` once (db/schema.sql does it).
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

resource "google_sql_database" "orders" {
  name     = "orders"
  instance = google_sql_database_instance.main.name
}

# The orders function and the relay log in as their service accounts: the password is a short-lived
# OAuth token. db/schema.sql gives each one only the privileges it uses.
resource "google_sql_user" "app" {
  for_each = {
    orders = google_service_account.orders.email
    relay  = google_service_account.relay.email
  }

  name     = trimsuffix(each.value, ".gserviceaccount.com")
  instance = google_sql_database_instance.main.name
  type     = "CLOUD_IAM_SERVICE_ACCOUNT"
}

# People who apply db/schema.sql, also through IAM.
resource "google_sql_user" "admins" {
  for_each = toset(var.db_admin_iam_users)

  name           = each.value
  instance       = google_sql_database_instance.main.name
  type           = "CLOUD_IAM_USER"
  database_roles = ["cloudsqlsuperuser"]
}

# --- Consumer state: one Firestore database per consumer ---------------------------------------------
# Each consumer owns its store: the processed-event markers (keyed by the envelope `id`) live there,
# and the IAM grant of one consumer cannot reach the other's database.

resource "google_firestore_database" "consumer" {
  for_each = local.function_consumers

  name                              = "${local.name}-${each.key}"
  location_id                       = var.region
  type                              = "FIRESTORE_NATIVE"
  concurrency_mode                  = "OPTIMISTIC"
  point_in_time_recovery_enablement = "POINT_IN_TIME_RECOVERY_ENABLED"
  delete_protection_state           = var.deletion_protection ? "DELETE_PROTECTION_ENABLED" : "DELETE_PROTECTION_DISABLED"
  deletion_policy                   = "DELETE" # delete_protection_state is what keeps prod safe

  cmek_config {
    kms_key_name = google_kms_crypto_key.stack.id
  }

  depends_on = [google_kms_crypto_key_iam_member.service_agents]
}
