# Container Apps environment in the VNet: the orders service (the producer), the outbox relay (a scheduled
# job) and the migrations (a manual job) all run here, next to PostgreSQL. One image, three entry points.
resource "azurerm_container_app_environment" "this" {
  name                       = "${local.name}-cae"
  location                   = azurerm_resource_group.this.location
  resource_group_name        = azurerm_resource_group.this.name
  infrastructure_subnet_id   = azurerm_subnet.this["apps"].id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id
  logs_destination           = "log-analytics"
  mutual_tls_enabled         = true
  zone_redundancy_enabled    = var.zone_redundant
  tags                       = var.tags

  workload_profile {
    name                  = "Consumption"
    workload_profile_type = "Consumption"
  }
}

locals {
  registry_server = var.container_registry_id == null ? null : split("/", var.app_image)[0]

  # Connection settings every component shares. Credentials are Entra ID tokens fetched at runtime
  # with each component's own identity (AZURE_CLIENT_ID): there is no password to pass.
  pg_env = {
    PGHOST        = azurerm_postgresql_flexible_server.this.fqdn
    PGDATABASE    = azurerm_postgresql_flexible_server_database.orders.name
    PGSSLMODE     = "verify-full"
    PGSSLROOTCERT = "/etc/ssl/certs/ca-certificates.crt" # Debian CA bundle in the python:slim image
  }
}

# --- orders service ------------------------------------------------------------

resource "azurerm_container_app" "orders" {
  name                         = "${local.name}-orders"
  resource_group_name          = azurerm_resource_group.this.name
  container_app_environment_id = azurerm_container_app_environment.this.id
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"
  tags                         = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app["orders"].id, azurerm_user_assigned_identity.pull.id]
  }

  dynamic "registry" {
    for_each = local.registry_server == null ? [] : [local.registry_server]
    content {
      server   = registry.value
      identity = azurerm_user_assigned_identity.pull.id
    }
  }

  # Internal to the environment unless orders_allowed_ip_ranges is set; then public, but only for those CIDRs.
  ingress {
    external_enabled           = length(var.orders_allowed_ip_ranges) > 0
    target_port                = 8080
    transport                  = "http"
    allow_insecure_connections = false

    dynamic "ip_security_restriction" {
      for_each = var.orders_allowed_ip_ranges
      content {
        name             = "allow-${ip_security_restriction.key}"
        action           = "Allow"
        ip_address_range = ip_security_restriction.value
      }
    }

    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    min_replicas = var.orders_min_replicas
    max_replicas = var.orders_max_replicas

    container {
      name    = "orders"
      image   = var.app_image
      command = ["python", "orders.py"]
      cpu     = 0.25
      memory  = "0.5Gi"

      dynamic "env" {
        for_each = merge(local.pg_env, {
          AZURE_CLIENT_ID = azurerm_user_assigned_identity.app["orders"].client_id
          PGUSER          = azurerm_user_assigned_identity.app["orders"].name # Entra principal = PostgreSQL role
        })
        content {
          name  = env.key
          value = env.value
        }
      }

      readiness_probe {
        transport = "HTTP"
        port      = 8080
        path      = "/healthz"
      }
      liveness_probe {
        transport = "HTTP"
        port      = 8080
        path      = "/healthz"
      }
    }

    http_scale_rule {
      name                = "http"
      concurrent_requests = "50"
    }
  }

  depends_on = [azurerm_role_assignment.pull]
}

# --- outbox relay ----------------------------------------------------------------
# Every run locks unpublished rows (FOR UPDATE SKIP LOCKED), sends them to the topic and marks them as
# published in the same transaction. Parallelism 1 keeps the outbox order; SKIP LOCKED makes an
# overlapping run harmless.

resource "azurerm_container_app_job" "relay" {
  name                         = "${local.name}-relay"
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  container_app_environment_id = azurerm_container_app_environment.this.id
  workload_profile_name        = "Consumption"
  replica_timeout_in_seconds   = var.relay_poll_seconds + 60
  replica_retry_limit          = 0 # the next scheduled run is the retry
  tags                         = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app["relay"].id, azurerm_user_assigned_identity.pull.id]
  }

  dynamic "registry" {
    for_each = local.registry_server == null ? [] : [local.registry_server]
    content {
      server   = registry.value
      identity = azurerm_user_assigned_identity.pull.id
    }
  }

  schedule_trigger_config {
    cron_expression          = var.relay_cron
    parallelism              = 1
    replica_completion_count = 1
  }

  template {
    container {
      name    = "relay"
      image   = var.app_image
      command = ["python", "relay.py"]
      cpu     = 0.25
      memory  = "0.5Gi"

      dynamic "env" {
        for_each = merge(local.pg_env, {
          AZURE_CLIENT_ID      = azurerm_user_assigned_identity.app["relay"].client_id
          PGUSER               = azurerm_user_assigned_identity.app["relay"].name
          SERVICEBUS_NAMESPACE = local.servicebus_fqdn
          TOPIC_NAME           = azurerm_servicebus_topic.orders.name
          RELAY_POLL_SECONDS   = tostring(var.relay_poll_seconds)
          RELAY_BATCH_SIZE     = tostring(var.relay_batch_size)
        })
        content {
          name  = env.key
          value = env.value
        }
      }
    }
  }

  depends_on = [azurerm_role_assignment.relay_sender, azurerm_role_assignment.pull]
}

# --- migrations ----------------------------------------------------------------------
# Started by hand (or by CI) after each deploy: creates the tables and the restricted roles of the
# orders service and the relay. It is the only Entra administrator of the server besides people.

resource "azurerm_container_app_job" "migrate" {
  name                         = "${local.name}-migrate"
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  container_app_environment_id = azurerm_container_app_environment.this.id
  workload_profile_name        = "Consumption"
  replica_timeout_in_seconds   = 600
  replica_retry_limit          = 1
  tags                         = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app["migrate"].id, azurerm_user_assigned_identity.pull.id]
  }

  dynamic "registry" {
    for_each = local.registry_server == null ? [] : [local.registry_server]
    content {
      server   = registry.value
      identity = azurerm_user_assigned_identity.pull.id
    }
  }

  manual_trigger_config {
    parallelism              = 1
    replica_completion_count = 1
  }

  template {
    container {
      name    = "migrate"
      image   = var.app_image
      command = ["python", "migrate.py"]
      cpu     = 0.25
      memory  = "0.5Gi"

      dynamic "env" {
        for_each = merge(local.pg_env, {
          AZURE_CLIENT_ID = azurerm_user_assigned_identity.app["migrate"].client_id
          PGUSER          = azurerm_user_assigned_identity.app["migrate"].name
          ORDERS_ROLE     = azurerm_user_assigned_identity.app["orders"].name
          ORDERS_OID      = azurerm_user_assigned_identity.app["orders"].principal_id
          RELAY_ROLE      = azurerm_user_assigned_identity.app["relay"].name
          RELAY_OID       = azurerm_user_assigned_identity.app["relay"].principal_id
        })
        content {
          name  = env.key
          value = env.value
        }
      }
    }
  }

  depends_on = [azurerm_postgresql_flexible_server_active_directory_administrator.migrate, azurerm_role_assignment.pull]
}
