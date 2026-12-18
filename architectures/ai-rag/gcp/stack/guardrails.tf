# Model Armor template: the orchestrator sends every question (sanitizeUserPrompt) and every answer
# (sanitizeModelResponse) through it. Model-agnostic, so it keeps working if the model changes.
resource "google_model_armor_template" "rag" {
  template_id = "${local.name}-rag"
  location    = local.model_armor_location

  filter_config {
    # Prompt injection and jailbreak attempts in the question.
    pi_and_jailbreak_filter_settings {
      filter_enforcement = "ENABLED"
      confidence_level   = var.model_armor_confidence
    }

    # Personal and sensitive data (Sensitive Data Protection basic infoTypes) in either direction.
    sdp_settings {
      basic_config {
        filter_enforcement = "ENABLED"
      }
    }

    # Phishing and malware links, e.g. planted in a source document and echoed in an answer.
    malicious_uri_filter_settings {
      filter_enforcement = "ENABLED"
    }

    rai_settings {
      dynamic "rai_filters" {
        for_each = ["DANGEROUS", "HARASSMENT", "HATE_SPEECH", "SEXUALLY_EXPLICIT"]
        content {
          filter_type      = rai_filters.value
          confidence_level = var.model_armor_confidence
        }
      }
    }
  }

  template_metadata {
    enforcement_type = "INSPECT_AND_BLOCK"

    # Sanitize logs contain the text that was inspected: they follow the same opt-in as prompt logging.
    log_sanitize_operations = var.log_prompts
    log_template_operations = true

    multi_language_detection {
      enable_multi_language_detection = true
    }
  }
}
