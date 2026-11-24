# --- PostgreSQL: Cloud SQL, private IP only, IAM database authentication ---------------------------

resource "google_sql_database_instance" "main" {
  name                = "${local.name}-pg"
  region              = local.region
  database_version    = "POSTGRES_18"
  deletion_protection = var.deletion_protection

  # checkov:skip=CKV_GCP_6:ssl_mode is ENCRYPTED_ONLY (TLS required). Client certificates are not required because identity comes from IAM tokens; requiring them would force the Auth Proxy or a connector on every client.
  # checkov:skip=CKV2_GCP_13:log_duration logs every statement; Query Insights already records latency per query.

  # No root_password: the built-in `postgres` user gets no password and nobody logs in with one.
  # People and the API log in with IAM (see users below), so there is no database password to store.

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
    # pgAudit: also run `CREATE EXTENSION pgaudit;` once in the database.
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

  depends_on = [google_service_networking_connection.services]
}

resource "google_sql_database" "app" {
  name     = "app"
  instance = google_sql_database_instance.main.name
}

# The API logs in as its service account: the password is a short-lived OAuth token.
resource "google_sql_user" "api" {
  name     = trimsuffix(google_service_account.api.email, ".gserviceaccount.com")
  instance = google_sql_database_instance.main.name
  type     = "CLOUD_IAM_SERVICE_ACCOUNT"
}

# People who run migrations and grants, also through IAM.
resource "google_sql_user" "admins" {
  for_each = toset(var.db_admin_iam_users)

  name           = each.value
  instance       = google_sql_database_instance.main.name
  type           = "CLOUD_IAM_USER"
  database_roles = ["cloudsqlsuperuser"]
}

# --- Cache: Memorystore for Valkey, reachable through Private Service Connect --------------------

resource "google_memorystore_instance" "cache" {
  instance_id    = "${local.name}-cache"
  location       = local.region
  engine_version = "VALKEY_8_0"
  mode           = "CLUSTER_DISABLED"
  shard_count    = 1
  node_type      = var.cache_node_type
  replica_count  = var.cache_replica_count

  # TLS with a Google-managed CA, and IAM tokens instead of a shared AUTH string.
  transit_encryption_mode = "SERVER_AUTHENTICATION"
  authorization_mode      = "IAM_AUTH"

  deletion_protection_enabled = var.deletion_protection

  desired_auto_created_endpoints {
    network    = google_compute_network.main.id
    project_id = local.project_id
  }

  engine_configs = {
    "maxmemory-policy" = "allkeys-lru"
  }

  depends_on = [google_network_connectivity_service_connection_policy.memorystore]
}

locals {
  # Primary endpoint of the cache (the PSC address created in the psc subnet).
  cache_host = try(one([
    for c in flatten([
      for e in google_memorystore_instance.cache.endpoints : [for conn in e.connections : conn.psc_auto_connection]
    ]) : c.ip_address if c.connection_type == "CONNECTION_TYPE_PRIMARY"
  ]), "")
}
