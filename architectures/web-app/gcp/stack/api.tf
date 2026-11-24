# The API: Cloud Run, reachable only through the load balancer, with its own service account
# and Direct VPC egress (no Serverless VPC Access connector) towards Cloud SQL and Valkey.
resource "google_cloud_run_v2_service" "api" {
  name                 = "${local.name}-api"
  location             = local.region
  ingress              = "INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER"
  default_uri_disabled = true
  deletion_protection  = var.deletion_protection

  # Ingress already limits callers to the load balancer (and this VPC); the browser cannot
  # present a Google identity, so the invoker IAM check is turned off instead of granting allUsers.
  invoker_iam_disabled = true

  template {
    service_account                  = google_service_account.api.email
    max_instance_request_concurrency = 80
    timeout                          = "30s"

    scaling {
      min_instance_count = var.api_min_instances
      max_instance_count = var.api_max_instances
    }

    vpc_access {
      # Only private ranges (Cloud SQL, Valkey) go through the VPC; Google APIs and the internet use Cloud Run's own egress.
      egress = "PRIVATE_RANGES_ONLY"
      network_interfaces {
        network    = google_compute_network.main.id
        subnetwork = google_compute_subnetwork.run.id
      }
    }

    containers {
      image = var.api_image

      ports {
        container_port = var.api_port
      }

      resources {
        limits = {
          cpu    = var.api_cpu
          memory = var.api_memory
        }
        cpu_idle          = true
        startup_cpu_boost = true
      }

      # Connection settings only; credentials are short-lived IAM tokens of the service account
      # (Cloud SQL IAM auth, Memorystore IAM auth) or come from Secret Manager below.
      env {
        name  = "DB_HOST"
        value = google_sql_database_instance.main.private_ip_address
      }
      env {
        name  = "DB_NAME"
        value = google_sql_database.app.name
      }
      env {
        name  = "DB_USER"
        value = google_sql_user.api.name
      }
      env {
        name  = "DB_INSTANCE_CONNECTION_NAME"
        value = google_sql_database_instance.main.connection_name
      }
      env {
        name  = "CACHE_HOST"
        value = local.cache_host
      }
      env {
        name  = "CACHE_PORT"
        value = "6379"
      }
      env {
        name = "APP_SECRET_KEY"
        value_source {
          secret_key_ref {
            secret  = google_secret_manager_secret.app.secret_id
            version = "latest"
          }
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
    google_secret_manager_secret_version.app,
    google_secret_manager_secret_iam_member.api_reads_app_secret,
  ]
}

# Serverless NEG: how the load balancer reaches Cloud Run.
resource "google_compute_region_network_endpoint_group" "api" {
  name                  = "${local.name}-api"
  region                = local.region
  network_endpoint_type = "SERVERLESS"

  cloud_run {
    service = google_cloud_run_v2_service.api.name
  }
}

resource "google_compute_backend_service" "api" {
  name                  = "${local.name}-api"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  protocol              = "HTTPS"
  security_policy       = google_compute_security_policy.api.id

  backend {
    group = google_compute_region_network_endpoint_group.api.id
  }

  log_config {
    enable      = true
    sample_rate = 1.0
  }
}
