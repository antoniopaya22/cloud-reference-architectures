variable "project" {
  description = "Short project name, used as the first part of every resource name."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.project))
    error_message = "project must be 2-21 lowercase letters, digits or hyphens and start with a letter."
  }
}

variable "environment" {
  description = "Environment name (dev, prod …)."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,9}$", var.environment))
    error_message = "environment must be 2-10 lowercase letters or digits."
  }
}

variable "region" {
  description = "Region of the functions, topics, scheduler, Firestore database, key ring and buckets (they must match for CMEK)."
  type        = string
  default     = "europe-west1"
}

variable "api_max_instances" {
  description = "Upper bound of producer instances (20 concurrent requests each)."
  type        = number
  default     = 5

  validation {
    condition     = var.api_max_instances >= 1 && var.api_max_instances <= 1000
    error_message = "api_max_instances must be between 1 and 1000."
  }
}

variable "api_invoker_members" {
  description = "IAM members allowed to call the producer (e.g. serviceAccount:frontend@…, group:team@example.com). Empty means nobody until you add one."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for m in var.api_invoker_members : can(regex("^(user|group|serviceAccount|domain|principal|principalSet):", m))])
    error_message = "api_invoker_members must be IAM members (user:, group:, serviceAccount:, domain:, principal: or principalSet:); allUsers is not allowed."
  }
}

variable "worker_memory" {
  description = "Memory per worker instance (Cloud Run format, e.g. 512Mi, 1Gi)."
  type        = string
  default     = "512Mi"
}

variable "worker_cpu" {
  description = "vCPUs per worker instance. At least 1 is needed to process more than one job at a time."
  type        = string
  default     = "1"
}

variable "worker_min_instances" {
  description = "Worker instances kept warm. 0 scales to zero when the queue is empty."
  type        = number
  default     = 0

  validation {
    condition     = var.worker_min_instances >= 0
    error_message = "worker_min_instances cannot be negative."
  }
}

variable "worker_max_instances" {
  description = "Upper bound of worker instances. With worker_concurrency it caps jobs in flight, which protects downstream services and the bill."
  type        = number
  default     = 3

  validation {
    condition     = var.worker_max_instances >= 1 && var.worker_max_instances <= 1000
    error_message = "worker_max_instances must be between 1 and 1000."
  }
}

variable "worker_concurrency" {
  description = "Jobs one worker instance processes at the same time."
  type        = number
  default     = 4

  validation {
    condition     = var.worker_concurrency >= 1 && var.worker_concurrency <= 1000
    error_message = "worker_concurrency must be between 1 and 1000."
  }
}

variable "job_timeout_seconds" {
  description = "Longest a job may run. Used as the worker timeout and as the push ack deadline (Pub/Sub allows at most 600 s)."
  type        = number
  default     = 300

  validation {
    condition     = var.job_timeout_seconds >= 10 && var.job_timeout_seconds <= 600
    error_message = "job_timeout_seconds must be between 10 and 600 (the push ack deadline limit)."
  }
}

variable "max_delivery_attempts" {
  description = "Delivery attempts before a message goes to the dead-letter topic (Pub/Sub accepts 5-100)."
  type        = number
  default     = 5

  validation {
    condition     = var.max_delivery_attempts >= 5 && var.max_delivery_attempts <= 100
    error_message = "max_delivery_attempts must be between 5 and 100."
  }
}

variable "retry_min_backoff_seconds" {
  description = "First wait before a failed delivery is retried; it grows exponentially up to retry_max_backoff_seconds."
  type        = number
  default     = 10

  validation {
    condition     = var.retry_min_backoff_seconds >= 0 && var.retry_min_backoff_seconds <= 600
    error_message = "retry_min_backoff_seconds must be between 0 and 600."
  }
}

variable "retry_max_backoff_seconds" {
  description = "Longest wait between retries of a failed delivery."
  type        = number
  default     = 600

  validation {
    condition     = var.retry_max_backoff_seconds >= var.retry_min_backoff_seconds && var.retry_max_backoff_seconds <= 600
    error_message = "retry_max_backoff_seconds must be between retry_min_backoff_seconds and 600."
  }
}

variable "dead_letter_retention_days" {
  description = "How long dead letters wait in their subscription for someone to inspect or replay them (1-31)."
  type        = number
  default     = 7

  validation {
    condition     = var.dead_letter_retention_days >= 1 && var.dead_letter_retention_days <= 31
    error_message = "dead_letter_retention_days must be between 1 and 31."
  }
}

variable "schedule" {
  description = "Cron expression of the periodic job."
  type        = string
  default     = "0 3 * * *"
}

variable "schedule_time_zone" {
  description = "Time zone of the schedule (IANA name). UTC avoids daylight saving surprises."
  type        = string
  default     = "Etc/UTC"
}

variable "scheduled_job_type" {
  description = "Job type the scheduler enqueues."
  type        = string
  default     = "nightly-report"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,30}$", var.scheduled_job_type))
    error_message = "scheduled_job_type must be 2-31 lowercase letters, digits or hyphens."
  }
}

variable "results_retention_days" {
  description = "Days results (and their status records) are kept before they expire."
  type        = number
  default     = 30

  validation {
    condition     = var.results_retention_days >= 1
    error_message = "results_retention_days must be at least 1."
  }
}

variable "oldest_message_alert_seconds" {
  description = "Alert when the oldest unacked job has waited longer than this."
  type        = number
  default     = 900
}

variable "alert_email" {
  description = "Address that receives the queue alerts. Null creates the policies without a notification channel."
  type        = string
  default     = null
}

variable "deletion_protection" {
  description = "Protect the Firestore database and keep the results bucket from being destroyed with objects in it. Turn on in production."
  type        = bool
  default     = false
}
