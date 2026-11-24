# Dedicated key for the state bucket: state is readable only by principals that can also use this key,
# and the key's own policy keeps CI away from its administration.
data "aws_iam_policy_document" "state_key" {
  # checkov:skip=CKV_AWS_109:Key policy: "*" is this key only; administration stays with the account (IAM policies decide who).
  # checkov:skip=CKV_AWS_111:Key policy: "*" is this key only.
  # checkov:skip=CKV_AWS_356:Key policy: "*" is this key only.

  statement {
    sid       = "AccountAdministers"
    actions   = ["kms:*"]
    resources = ["*"] # in a key policy "*" means this key
    principals {
      type        = "AWS"
      identifiers = ["arn:${local.partition}:iam::${local.account}:root"]
    }
  }

  # Belt and braces next to the permissions boundary: even if a CI role were given kms:* elsewhere,
  # the key policy refuses to let it disable, delete or re-policy the state key.
  statement {
    sid    = "CiCannotAdministerStateKey"
    effect = "Deny"
    actions = [
      "kms:PutKeyPolicy",
      "kms:ScheduleKeyDeletion",
      "kms:DisableKey",
      "kms:DisableKeyRotation",
      "kms:UpdateKeyDescription",
      "kms:CreateAlias",
      "kms:UpdateAlias",
      "kms:DeleteAlias",
    ]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:PrincipalArn"
      values   = local.ci_role_arns
    }
  }
}

resource "aws_kms_key" "state" {
  description             = "${var.project} Terraform state"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.state_key.json
}

resource "aws_kms_alias" "state" {
  name          = "alias/${var.project}-tfstate"
  target_key_id = aws_kms_key.state.key_id
}
