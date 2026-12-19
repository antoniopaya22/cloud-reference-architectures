# WAF in front of CloudFront: AWS managed rules, a per-IP rate limit for the whole site and a much lower
# one for the form. CloudFront-scoped web ACLs live in us-east-1; the per-resource region places them there.
resource "aws_wafv2_web_acl" "edge" {
  region      = "us-east-1"
  name        = "${local.name}-edge"
  description = "AWS managed rules and per-IP rate limits in front of CloudFront"
  scope       = "CLOUDFRONT"

  default_action {
    allow {}
  }

  # checkov:skip=CKV_AWS_192:AWSManagedRulesKnownBadInputsRuleSet (Log4j rules) is in the dynamic block below, which checkov does not expand.

  dynamic "rule" {
    for_each = {
      AWSManagedRulesAmazonIpReputationList = 10
      AWSManagedRulesCommonRuleSet          = 20
      AWSManagedRulesKnownBadInputsRuleSet  = 30
    }
    content {
      name     = rule.key
      priority = rule.value

      override_action {
        none {}
      }

      statement {
        managed_rule_group_statement {
          vendor_name = "AWS"
          name        = rule.key
        }
      }

      visibility_config {
        cloudwatch_metrics_enabled = true
        sampled_requests_enabled   = true
        metric_name                = rule.key
      }
    }
  }

  # The form is the only thing that costs money per request and stores data: a much lower limit.
  rule {
    name     = "rate-limit-form-per-ip"
    priority = 40

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit              = var.form_rate_limit
        aggregate_key_type = "IP"

        scope_down_statement {
          byte_match_statement {
            search_string         = "/api/"
            positional_constraint = "STARTS_WITH"

            field_to_match {
              uri_path {}
            }

            text_transformation {
              priority = 0
              type     = "NONE"
            }
          }
        }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      sampled_requests_enabled   = true
      metric_name                = "rate-limit-form-per-ip"
    }
  }

  rule {
    name     = "rate-limit-per-ip"
    priority = 50

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit              = var.waf_rate_limit
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      sampled_requests_enabled   = true
      metric_name                = "rate-limit-per-ip"
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    sampled_requests_enabled   = true
    metric_name                = "${local.name}-edge"
  }
}

# WAF log groups must be named aws-waf-logs-* and sit in the web ACL's region (us-east-1).
resource "aws_cloudwatch_log_group" "waf" {
  region            = "us-east-1"
  name              = "aws-waf-logs-${local.name}"
  retention_in_days = var.log_retention_days

  # checkov:skip=CKV_AWS_158:The stack key is regional and this group must live in us-east-1; it uses CloudWatch Logs' default encryption.
  # checkov:skip=CKV_AWS_338:Retention is set per environment (log_retention_days); keep a year where audit rules require it.
}

resource "aws_wafv2_web_acl_logging_configuration" "edge" {
  region                  = "us-east-1"
  resource_arn            = aws_wafv2_web_acl.edge.arn
  log_destination_configs = [aws_cloudwatch_log_group.waf.arn]

  # Only keep requests WAF blocked or counted; allowed traffic is in the CloudFront logs.
  logging_filter {
    default_behavior = "DROP"

    filter {
      behavior    = "KEEP"
      requirement = "MEETS_ANY"
      condition {
        action_condition {
          action = "BLOCK"
        }
      }
      condition {
        action_condition {
          action = "COUNT"
        }
      }
    }
  }
}
