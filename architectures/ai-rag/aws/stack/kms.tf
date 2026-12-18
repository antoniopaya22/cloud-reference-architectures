# One customer-managed key for the stack: documents, vectors (Aurora storage, Performance Insights, master secret),
# the guardrail, image repositories, the ingestion dead-letter queue and every log group. It rotates yearly and can
# be audited or revoked independently of other stacks.
data "aws_iam_policy_document" "kms" {
  # checkov:skip=CKV_AWS_109:Key policy: "*" is this key only; administration stays with the account.
  # checkov:skip=CKV_AWS_111:Key policy: "*" is this key only.
  # checkov:skip=CKV_AWS_356:Key policy: "*" is this key only.

  statement {
    sid       = "AccountAdministers"
    actions   = ["kms:*"]
    resources = ["*"] # in a key policy "*" means this key
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${local.account_id}:root"]
    }
  }

  statement {
    sid       = "CloudWatchLogsUseKey"
    actions   = ["kms:Encrypt*", "kms:Decrypt*", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:Describe*"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["logs.${local.region}.amazonaws.com"]
    }
    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:aws:logs:${local.region}:${local.account_id}:log-group:*${local.name}*"]
    }
  }
}

resource "aws_kms_key" "stack" {
  description             = "${local.name} ai-rag documents, vectors, guardrail and logs"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.kms.json
}

resource "aws_kms_alias" "stack" {
  name          = "alias/${local.name}-ai-rag"
  target_key_id = aws_kms_key.stack.key_id
}
