# Cloud Armor on the form backend: OWASP preconfigured WAF rules, Log4j signatures, a per-IP rate-based
# ban and adaptive (layer 7 DDoS) protection. The pages are static and cached at the edge (see README).
locals {
  waf_rules = {
    1000 = "sqli-v33-stable"
    1001 = "xss-v33-stable"
    1002 = "lfi-v33-stable"
    1003 = "rfi-v33-stable"
    1004 = "rce-v33-stable"
    1005 = "methodenforcement-v33-stable"
    1006 = "scannerdetection-v33-stable"
    1007 = "protocolattack-v33-stable"
  }
}

resource "google_compute_security_policy" "form" {
  name        = "${local.name}-form"
  description = "WAF and rate limiting for ${local.name} /api"
  type        = "CLOUD_ARMOR"

  adaptive_protection_config {
    layer_7_ddos_defense_config {
      enable = true
    }
  }

  advanced_options_config {
    json_parsing = "STANDARD"
    log_level    = "NORMAL"
  }

  # Sensitivity 1 blocks the high-confidence signatures; raise it after tuning exclusions on real traffic.
  dynamic "rule" {
    for_each = local.waf_rules
    content {
      priority    = rule.key
      action      = "deny(403)"
      description = "Preconfigured WAF: ${rule.value}"
      match {
        expr {
          expression = "evaluatePreconfiguredWaf('${rule.value}', {'sensitivity': 1})"
        }
      }
    }
  }

  # Log4Shell (CVE-2021-44228) signatures, all sensitivity levels.
  rule {
    priority    = 1009
    action      = "deny(403)"
    description = "Preconfigured: cve-canary (Log4j)"
    match {
      expr {
        expression = "evaluatePreconfiguredExpr('cve-canary')"
      }
    }
  }

  rule {
    priority    = 2000
    action      = "rate_based_ban"
    description = "Per-IP rate limit on the form; offenders are banned for 10 minutes"
    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
    rate_limit_options {
      conform_action   = "allow"
      exceed_action    = "deny(429)"
      enforce_on_key   = "IP"
      ban_duration_sec = 600
      rate_limit_threshold {
        count        = var.rate_limit_per_minute
        interval_sec = 60
      }
    }
  }

  rule {
    priority    = 2147483647
    action      = "allow"
    description = "Default: allow what no rule above blocked"
    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
  }
}
