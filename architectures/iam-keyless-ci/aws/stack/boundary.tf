# Permissions boundary of the apply role.
#
# A boundary grants nothing: the role can do what its policies allow AND the boundary allows.
# "Allow *" keeps apply_policy_arns in charge of what the role may do; the Deny statements are the
# part that matters and win over any Allow, whatever policies are attached to the role later.
data "aws_iam_policy_document" "apply_boundary" {
  # checkov:skip=CKV_AWS_1:Permissions boundary, not a grant: "Allow *" caps nothing so the attached policies decide; the Deny statements below are the protection.
  # checkov:skip=CKV_AWS_49:Permissions boundary, not a grant (see above).

  statement {
    sid       = "AllowWhatAttachedPoliciesAllow"
    actions   = ["*"]
    resources = ["*"]
  }

  # The CI identities, the OIDC trust and this boundary are owned by the bootstrap stack only.
  statement {
    sid    = "DenyChangesToCiIdentities"
    effect = "Deny"
    actions = [
      "iam:Add*",
      "iam:Attach*",
      "iam:Create*",
      "iam:Delete*",
      "iam:Detach*",
      "iam:PassRole",
      "iam:Put*",
      "iam:Remove*",
      "iam:Set*",
      "iam:Tag*",
      "iam:Untag*",
      "iam:Update*",
    ]
    resources = concat(local.ci_role_arns, [
      local.boundary_arn,
      "arn:${local.partition}:iam::${local.account}:oidc-provider/${local.github_issuer}",
    ])
  }

  # Nobody acting through this role can strip a boundary off a role or user.
  statement {
    sid    = "DenyBoundaryRemoval"
    effect = "Deny"
    actions = [
      "iam:DeleteRolePermissionsBoundary",
      "iam:DeleteUserPermissionsBoundary",
    ]
    resources = ["*"]
  }

  # Without this, apply could create a role with AdministratorAccess, pass it to a Lambda function or
  # trust itself in it, and act outside the boundary. With it, every role or user that apply creates
  # carries this same boundary, so nothing it creates can do more than apply itself.
  dynamic "statement" {
    for_each = var.require_boundary_on_new_roles ? [1] : []
    content {
      sid    = "NewPrincipalsCarryThisBoundary"
      effect = "Deny"
      actions = [
        "iam:CreateRole",
        "iam:PutRolePermissionsBoundary",
        "iam:CreateUser",
        "iam:PutUserPermissionsBoundary",
      ]
      resources = ["*"]
      condition {
        test     = "StringNotEquals"
        variable = "iam:PermissionsBoundary"
        values   = [local.boundary_arn]
      }
    }
  }

  # Keyless means keyless: no long-lived credentials created by CI.
  statement {
    sid    = "DenyStaticCredentials"
    effect = "Deny"
    actions = [
      "iam:CreateAccessKey",
      "iam:CreateLoginProfile",
      "iam:UpdateLoginProfile",
      "iam:CreateServiceSpecificCredential",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "ProtectStateBucket"
    effect    = "Deny"
    actions   = local.state_bucket_admin_actions
    resources = [local.state_bucket_arn]
  }

  statement {
    sid    = "ProtectStateHistory"
    effect = "Deny"
    actions = [
      "s3:DeleteObjectVersion",
      "s3:BypassGovernanceRetention",
      "s3:PutObjectRetention",
      "s3:PutObjectLegalHold",
    ]
    resources = ["${local.state_bucket_arn}/*"]
  }

  statement {
    sid       = "ProtectBootstrapState"
    effect    = "Deny"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${local.state_bucket_arn}/${local.bootstrap_state_prefix}*"]
  }

  statement {
    sid    = "ProtectStateKey"
    effect = "Deny"
    actions = [
      "kms:PutKeyPolicy",
      "kms:ScheduleKeyDeletion",
      "kms:DisableKey",
      "kms:DisableKeyRotation",
      "kms:CreateGrant",
      "kms:RevokeGrant",
      "kms:RetireGrant",
    ]
    resources = [aws_kms_key.state.arn]
  }
}

resource "aws_iam_policy" "apply_boundary" {
  name        = local.boundary_name
  description = "Permissions boundary for ${local.apply_role_name} and every principal it creates"
  policy      = data.aws_iam_policy_document.apply_boundary.json
}
