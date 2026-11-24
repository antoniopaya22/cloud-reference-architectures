# Container Apps environment on the Consumption profile, without a VNet: Service Bus Standard has no
# private endpoints, so a VNet would only add cost here (see README). Logs go to Azure Monitor and from
# there to Log Analytics through a diagnostic setting, so the workspace needs no shared key.
resource "azurerm_container_app_environment" "this" {
  name                = "${local.name}-cae"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  logs_destination    = "azure-monitor"
  tags                = var.tags

  workload_profile {
    name                  = "Consumption"
    workload_profile_type = "Consumption"
  }
}

locals {
  # Endpoints and names only: no connection string or key reaches any container.
  common_env = {
    SERVICEBUS_NAMESPACE = "${azurerm_servicebus_namespace.this.name}.servicebus.windows.net"
    QUEUE_NAME           = azurerm_servicebus_queue.jobs.name
    TABLE_ENDPOINT       = azurerm_storage_account.this.primary_table_endpoint
    TABLE_NAME           = azurerm_storage_table.jobs.name
    BLOB_ENDPOINT        = azurerm_storage_account.this.primary_blob_endpoint
    RESULTS_CONTAINER    = azurerm_storage_container.results.name
    MAX_DELIVERY_COUNT   = tostring(var.queue_max_delivery_count)
  }
}

# Producer: POST /jobs records the job as pending and sends it to the queue; GET /jobs/{id} reads its status.
resource "azurerm_container_app" "api" {
  name                         = "${local.app_prefix}-api"
  resource_group_name          = azurerm_resource_group.this.name
  container_app_environment_id = azurerm_container_app_environment.this.id
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"
  tags                         = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.this["api"].id]
  }

  dynamic "registry" {
    for_each = local.registry_server == null ? [] : [1]
    content {
      server   = local.registry_server
      identity = azurerm_user_assigned_identity.this["api"].id
    }
  }

  ingress {
    external_enabled           = true
    target_port                = 8080
    transport                  = "http"
    allow_insecure_connections = false

    dynamic "ip_security_restriction" {
      for_each = var.api_allowed_ip_ranges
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
    min_replicas = var.api_min_replicas
    max_replicas = var.api_max_replicas

    container {
      name   = "api"
      image  = var.app_image
      args   = ["serve"]
      cpu    = 0.25
      memory = "0.5Gi"

      dynamic "env" {
        for_each = merge(local.common_env, { AZURE_CLIENT_ID = azurerm_user_assigned_identity.this["api"].client_id })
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

  depends_on = [azurerm_role_assignment.runtime, azurerm_role_assignment.acr_pull]

  lifecycle {
    # CI deploys new images (az containerapp update --image); Terraform must not roll them back.
    ignore_changes = [template[0].container[0].image]
  }
}

# Worker: an event-driven job. KEDA watches the queue length and starts executions (none while the queue
# is empty); each execution drains up to worker_messages_per_execution messages and exits.
resource "azurerm_container_app_job" "worker" {
  name                         = "${local.app_prefix}-work"
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  container_app_environment_id = azurerm_container_app_environment.this.id
  workload_profile_name        = "Consumption"
  replica_timeout_in_seconds   = var.worker_timeout_seconds
  replica_retry_limit          = 0 # a failed execution leaves its message locked; Service Bus redelivers it
  tags                         = var.tags

  identity {
    type = "UserAssigned"
    identity_ids = [
      azurerm_user_assigned_identity.this["worker"].id,
      azurerm_user_assigned_identity.this["scaler"].id,
    ]
  }

  dynamic "registry" {
    for_each = local.registry_server == null ? [] : [1]
    content {
      server   = local.registry_server
      identity = azurerm_user_assigned_identity.this["worker"].id
    }
  }

  event_trigger_config {
    parallelism              = 1
    replica_completion_count = 1

    scale {
      min_executions              = 0 # nothing runs, and nothing is billed, while the queue is empty
      max_executions              = var.worker_max_executions
      polling_interval_in_seconds = var.worker_polling_interval_seconds

      rules {
        name             = "servicebus-queue-length"
        custom_rule_type = "azure-servicebus"
        identity_id      = azurerm_user_assigned_identity.this["scaler"].id
        metadata = {
          namespace    = azurerm_servicebus_namespace.this.name
          queueName    = azurerm_servicebus_queue.jobs.name
          messageCount = tostring(var.worker_messages_per_execution)
        }
      }
    }
  }

  template {
    container {
      name   = "worker"
      image  = var.app_image
      args   = ["work"]
      cpu    = var.worker_cpu
      memory = var.worker_memory

      dynamic "env" {
        for_each = merge(local.common_env, {
          AZURE_CLIENT_ID     = azurerm_user_assigned_identity.this["worker"].client_id
          WORKER_MAX_MESSAGES = tostring(var.worker_messages_per_execution)
        })
        content {
          name  = env.key
          value = env.value
        }
      }
    }
  }

  depends_on = [azurerm_role_assignment.runtime, azurerm_role_assignment.acr_pull]

  lifecycle {
    ignore_changes = [template[0].container[0].image]
  }
}

# Scheduler: a scheduled job that only enqueues the periodic job (job_id "nightly-report:<UTC date>"), so
# it inherits the queue's retries, dead-lettering and the worker's scaling. Duplicate detection on the
# queue drops a second enqueue of the same period.
resource "azurerm_container_app_job" "scheduler" {
  name                         = "${local.app_prefix}-cron"
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  container_app_environment_id = azurerm_container_app_environment.this.id
  workload_profile_name        = "Consumption"
  replica_timeout_in_seconds   = 120
  replica_retry_limit          = 2
  tags                         = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.this["scheduler"].id]
  }

  dynamic "registry" {
    for_each = local.registry_server == null ? [] : [1]
    content {
      server   = local.registry_server
      identity = azurerm_user_assigned_identity.this["scheduler"].id
    }
  }

  schedule_trigger_config {
    cron_expression          = var.schedule_cron # UTC
    parallelism              = 1
    replica_completion_count = 1
  }

  template {
    container {
      name   = "scheduler"
      image  = var.app_image
      args   = ["enqueue", "nightly-report"]
      cpu    = 0.25
      memory = "0.5Gi"

      env {
        name  = "SERVICEBUS_NAMESPACE"
        value = local.common_env.SERVICEBUS_NAMESPACE
      }
      env {
        name  = "QUEUE_NAME"
        value = local.common_env.QUEUE_NAME
      }
      env {
        name  = "AZURE_CLIENT_ID"
        value = azurerm_user_assigned_identity.this["scheduler"].client_id
      }
    }
  }

  depends_on = [azurerm_role_assignment.runtime, azurerm_role_assignment.acr_pull]

  lifecycle {
    ignore_changes = [template[0].container[0].image]
  }
}
