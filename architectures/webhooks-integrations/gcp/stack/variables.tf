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
  description = "Region of every regional resource (receiver, function, Firestore, secrets, key ring). CMEK keys must live where the data lives."
  type        = string
  default     = "europe-west1"
}

# --- inbound -------------------------------------------------------------------

variable "webhook_providers" {
  description = "Webhook providers accepted on POST /webhooks/{provider}. Each one gets its own signing secret."
  type        = set(string)
  default     = ["example"]

  validation {
    condition     = length(var.webhook_providers) > 0 && alltrue([for p in var.webhook_providers : can(regex("^[a-z][a-z0-9-]{1,30}$", p))])
    error_message = "webhook_providers needs at least one name of 2-31 lowercase letters, digits or hyphens, starting with a letter."
  }
}

variable "signing_secret_version" {
  description = "Bump to store a newly generated signing secret as the latest version of every provider's secret. Usually you add the provider's own secret with gcloud instead."
  type        = number
  default     = 1

  validation {
    condition     = var.signing_secret_version >= 1 && floor(var.signing_secret_version) == var.signing_secret_version
    error_message = "signing_secret_version must be a whole number of 1 or more."
  }
}

variable "signature_tolerance_seconds" {
  description = "How far webhook-timestamp may be from the receiver's clock, in either direction. Older or newer signed requests are rejected as replays."
  type        = number
  default     = 300

  validation {
    condition     = var.signature_tolerance_seconds >= 30 && var.signature_tolerance_seconds <= 900
    error_message = "signature_tolerance_seconds must be between 30 and 900."
  }
}

variable "receiver_image" {
  description = "Image of the receiver for the first deployment. `gcloud run deploy --source src/receiver` deploys the code afterwards; Terraform ignores the change."
  type        = string
  default     = "us-docker.pkg.dev/cloudrun/container/hello"
}

variable "receiver_min_instances" {
  description = "Receiver instances kept warm. 1 avoids a cold start on the first webhook after an idle period."
  type        = number
  default     = 0
}

variable "receiver_max_instances" {
  description = "Upper bound of receiver instances; with the per-instance concurrency it caps load on Firestore and the bill."
  type        = number
  default     = 5

  validation {
    condition     = var.receiver_max_instances >= 1 && var.receiver_max_instances <= 1000
    error_message = "receiver_max_instances must be between 1 and 1000."
  }
}

variable "receiver_concurrency" {
  description = "Requests one receiver instance serves at the same time."
  type        = number
  default     = 40

  validation {
    condition     = var.receiver_concurrency >= 1 && var.receiver_concurrency <= 1000
    error_message = "receiver_concurrency must be between 1 and 1000."
  }
}

variable "inbox_retention_days" {
  description = "Days a raw event stays in the inbox before the Firestore TTL policy deletes it. Keep it longer than any replay you may need."
  type        = number
  default     = 7

  validation {
    condition     = var.inbox_retention_days >= 1 && var.inbox_retention_days <= 3650
    error_message = "inbox_retention_days must be between 1 and 3650."
  }
}

# --- queue and processor -------------------------------------------------------

variable "topic_retention" {
  description = "How long the topic keeps every message (acknowledged or not), so the subscription can seek back and reprocess. Empty disables topic retention."
  type        = string
  default     = "86400s"
}

variable "max_delivery_attempts" {
  description = "Deliveries of one message to the processor before it is moved to the dead-letter topic (5-100)."
  type        = number
  default     = 5

  validation {
    condition     = var.max_delivery_attempts >= 5 && var.max_delivery_attempts <= 100
    error_message = "Pub/Sub accepts 5 to 100 delivery attempts."
  }
}

variable "processor_max_instances" {
  description = "Upper bound of processor instances. Each handles one event at a time, so this is the most concurrent calls the third-party API receives."
  type        = number
  default     = 3

  validation {
    condition     = var.processor_max_instances >= 1 && var.processor_max_instances <= 1000
    error_message = "processor_max_instances must be between 1 and 1000."
  }
}

variable "processor_memory" {
  description = "Memory per processor instance."
  type        = string
  default     = "256Mi"
}

variable "target_url" {
  description = "Third-party API the processor forwards each event to (HTTPS). Empty: the processor only logs, which is enough to try the stack."
  type        = string
  default     = ""

  validation {
    condition     = var.target_url == "" || can(regex("^https://[^\\s]+$", var.target_url))
    error_message = "target_url must be empty or an https:// URL."
  }
}

variable "target_timeout_seconds" {
  description = "Timeout of one outbound call."
  type        = number
  default     = 5

  validation {
    condition     = var.target_timeout_seconds >= 1 && var.target_timeout_seconds <= 15
    error_message = "target_timeout_seconds must be between 1 and 15 (the processor's 60 s deadline covers three attempts plus back-off)."
  }
}

variable "target_max_attempts" {
  description = "Outbound attempts per delivery (exponential back-off with full jitter between them). Pub/Sub redelivery retries again later."
  type        = number
  default     = 3

  validation {
    condition     = var.target_max_attempts >= 1 && var.target_max_attempts <= 3
    error_message = "target_max_attempts must be between 1 and 3 to fit the processor's 60 s deadline."
  }
}

# --- operations ----------------------------------------------------------------

variable "alert_email" {
  description = "E-mail that receives dead-letter, lag and receiver alerts. Empty creates the alert policies without a notification channel."
  type        = string
  default     = ""
}

variable "lag_alert_seconds" {
  description = "Alert when the oldest unacknowledged message of the processor subscription is older than this."
  type        = number
  default     = 900
}

variable "deletion_protection" {
  description = "Protect the inbox database and the receiver service from deletion. Turn on in production."
  type        = bool
  default     = false
}
