# ── Applied in: management account ────────────────────────────────────────────
# Service control policies set the ceiling of what any principal in a member account can do.
# They never apply to the management account, which is why nothing but billing and the
# organization itself should run there.

locals {
  exempt_principal_arns = [for r in var.scp_exempt_role_names : "arn:aws:iam::*:role/${r}"]

  # Services that are global or whose control plane lives in us-east-1. Calls to them carry
  # us-east-1 as aws:RequestedRegion and must not be caught by the region guardrail.
  global_service_actions = [
    "a4b:*", "access-analyzer:*", "account:*", "acm:*", "aws-marketplace-management:*", "aws-marketplace:*",
    "aws-portal:*", "billing:*", "budgets:*", "ce:*", "chime:*", "cloudfront:*", "config:*", "cur:*",
    "directconnect:*", "ec2:DescribeRegions", "ec2:DescribeTransitGateways", "ec2:DescribeVpnGateways",
    "fms:*", "freetier:*", "globalaccelerator:*", "health:*", "iam:*", "importexport:*", "invoicing:*",
    "kms:*", "mobileanalytics:*", "networkmanager:*", "organizations:*", "payments:*", "pricing:*",
    "route53:*", "route53domains:*", "route53-recovery-cluster:*", "route53-recovery-control-config:*",
    "route53-recovery-readiness:*", "s3:GetAccountPublic*", "s3:ListAllMyBuckets",
    "s3:ListMultiRegionAccessPoints", "s3:PutAccountPublic*", "shield:*", "sts:*", "support:*",
    "tax:*", "trustedadvisor:*", "waf-regional:*", "waf:*", "wafv2:*", "wellarchitected:*",
  ]

  scps = {
    deny-leaving-organization = {
      description = "Member accounts cannot leave the organization."
      targets     = ["root"]
      content = {
        Version = "2012-10-17"
        Statement = [{
          Sid      = "DenyLeaveOrganization"
          Effect   = "Deny"
          Action   = ["organizations:LeaveOrganization"]
          Resource = "*"
        }]
      }
    }

    protect-security-services = {
      description = "Nobody in a member account can stop or weaken CloudTrail, GuardDuty, Config or Security Hub."
      targets     = ["root"]
      content = {
        Version = "2012-10-17"
        Statement = [{
          Sid    = "DenyDisablingSecurityServices"
          Effect = "Deny"
          Action = [
            "cloudtrail:DeleteTrail", "cloudtrail:StopLogging", "cloudtrail:UpdateTrail",
            "guardduty:DeleteDetector", "guardduty:UpdateDetector", "guardduty:DisassociateFromAdministratorAccount",
            "guardduty:DisassociateFromMasterAccount", "guardduty:DisassociateMembers", "guardduty:DeleteMembers",
            "guardduty:StopMonitoringMembers", "guardduty:DeletePublishingDestination",
            "config:DeleteConfigurationRecorder", "config:StopConfigurationRecorder", "config:DeleteDeliveryChannel",
            "config:DeleteConfigurationAggregator", "config:DeleteRetentionConfiguration",
            "securityhub:DisableSecurityHub", "securityhub:DisassociateFromAdministratorAccount",
            "securityhub:DisassociateFromMasterAccount", "securityhub:DisassociateMembers",
            "securityhub:DeleteMembers", "securityhub:BatchDisableStandards",
          ]
          Resource = "*"
          Condition = {
            ArnNotLike = { "aws:PrincipalARN" = local.exempt_principal_arns }
          }
        }]
      }
    }

    deny-root-user = {
      description = "The root user of a member account can do nothing; use Identity Center or a root session from the management account."
      targets     = ["root"]
      content = {
        Version = "2012-10-17"
        Statement = [{
          Sid      = "DenyRootUser"
          Effect   = "Deny"
          Action   = "*"
          Resource = "*"
          Condition = {
            StringLike = { "aws:PrincipalArn" = ["arn:aws:iam::*:root"] }
          }
        }]
      }
    }

    region-allow-list = {
      description = "Regional services can only be used in the allowed regions."
      targets     = ["root"]
      content = {
        Version = "2012-10-17"
        Statement = [{
          Sid       = "DenyOutsideAllowedRegions"
          Effect    = "Deny"
          NotAction = local.global_service_actions
          Resource  = "*"
          Condition = {
            StringNotEquals = { "aws:RequestedRegion" = var.allowed_regions }
            ArnNotLike      = { "aws:PrincipalARN" = local.exempt_principal_arns }
          }
        }]
      }
    }

    deny-all = {
      description = "Accounts in Suspended can do nothing; they wait there to be closed."
      targets     = ["suspended"]
      content = {
        Version = "2012-10-17"
        Statement = [{
          Sid      = "DenyEverything"
          Effect   = "Deny"
          Action   = "*"
          Resource = "*"
        }]
      }
    }
  }

  scp_attachments = merge([
    for name, scp in local.scps : { for t in scp.targets : "${name}/${t}" => { policy = name, target = t } }
  ]...)

  policy_targets = merge({ root = local.root_id }, local.ou_ids)
}

resource "aws_organizations_policy" "scp" {
  for_each = local.scps

  name        = "${local.name}-${each.key}"
  description = each.value.description
  type        = "SERVICE_CONTROL_POLICY"
  content     = jsonencode(each.value.content)

  depends_on = [aws_organizations_organization.this]
}

resource "aws_organizations_policy_attachment" "scp" {
  for_each = local.scp_attachments

  policy_id = aws_organizations_policy.scp[each.value.policy].id
  target_id = local.policy_targets[each.value.target]
}

# Tag policy: fixes the spelling of the repository's tag keys and the allowed environment values.
# Tag policies report non-compliance everywhere and reject it only on the enforced_for resource types;
# presence of the tags is enforced by the pipelines (default_tags), not by AWS.
locals {
  tag_policy = {
    tags = merge(
      { for k in ["project", "managed-by", "repository", "case"] : k => { tag_key = { "@@assign" = k } } },
      {
        environment = {
          tag_key      = { "@@assign" = "environment" }
          tag_value    = { "@@assign" = var.allowed_environments }
          enforced_for = { "@@assign" = var.tag_policy_enforced_for }
        }
      },
    )
  }
}

resource "aws_organizations_policy" "tags" {
  name        = "${local.name}-tags"
  description = "Tag keys and environment values used by every stack in this repository."
  type        = "TAG_POLICY"
  content     = jsonencode(local.tag_policy)

  depends_on = [aws_organizations_organization.this]
}

resource "aws_organizations_policy_attachment" "tags" {
  policy_id = aws_organizations_policy.tags.id
  target_id = local.root_id
}
