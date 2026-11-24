# Bedrock Guardrails, applied by the orchestrator: ApplyGuardrail on the question before anything else, and the
# same guardrail on the Converse call, which checks the answer and whether it is grounded in the retrieved chunks.

locals {
  content_filters = {
    SEXUAL        = { input = "HIGH", output = "HIGH" }
    VIOLENCE      = { input = "HIGH", output = "HIGH" }
    HATE          = { input = "HIGH", output = "HIGH" }
    INSULTS       = { input = "HIGH", output = "HIGH" }
    MISCONDUCT    = { input = "HIGH", output = "HIGH" }
    PROMPT_ATTACK = { input = "HIGH", output = "NONE" } # jailbreaks and injected instructions; input only by design
  }

  # Personal data is masked in answers; credentials are blocked both ways. Users may type their own e-mail address.
  pii_anonymize_output = ["EMAIL", "PHONE", "NAME", "ADDRESS", "US_SOCIAL_SECURITY_NUMBER"]
  pii_block            = ["CREDIT_DEBIT_CARD_NUMBER", "AWS_ACCESS_KEY", "AWS_SECRET_KEY", "PASSWORD"]
}

resource "aws_bedrock_guardrail" "main" {
  name                      = "${local.name}-rag"
  description               = "Input and output guardrail of the ${local.name} RAG assistant"
  blocked_input_messaging   = "Sorry, I can't help with that request."
  blocked_outputs_messaging = "Sorry, I can't answer that from the documents you have access to."
  kms_key_arn               = aws_kms_key.stack.arn

  content_policy_config {
    dynamic "filters_config" {
      for_each = local.content_filters
      content {
        type            = filters_config.key
        input_strength  = filters_config.value.input
        output_strength = filters_config.value.output
      }
    }
  }

  sensitive_information_policy_config {
    dynamic "pii_entities_config" {
      for_each = toset(local.pii_anonymize_output)
      content {
        type           = pii_entities_config.value
        action         = "ANONYMIZE"
        input_enabled  = false
        output_enabled = true
        output_action  = "ANONYMIZE"
      }
    }

    dynamic "pii_entities_config" {
      for_each = toset(local.pii_block)
      content {
        type   = pii_entities_config.value
        action = "BLOCK"
      }
    }
  }

  word_policy_config {
    managed_word_lists_config {
      type = "PROFANITY"
    }
  }

  contextual_grounding_policy_config {
    filters_config {
      type      = "GROUNDING"
      threshold = var.grounding_threshold
    }
    filters_config {
      type      = "RELEVANCE"
      threshold = var.relevance_threshold
    }
  }
}

# The orchestrator pins a numbered version, never DRAFT: a guardrail change is a new version, like a deploy.
resource "aws_bedrock_guardrail_version" "main" {
  guardrail_arn = aws_bedrock_guardrail.main.guardrail_arn
  description   = "Published by Terraform"
  skip_destroy  = true # older versions stay available for rollback

  lifecycle {
    replace_triggered_by = [aws_bedrock_guardrail.main]
  }
}

# --- opt-in prompt logging ---------------------------------------------------
# Bedrock model invocation logging records full prompts and answers. It is one setting per account and region,
# so it is off unless log_prompts = true, and then it covers every Bedrock call in this account and region.

resource "aws_cloudwatch_log_group" "invocations" {
  count = var.log_prompts ? 1 : 0

  name              = "/aws/bedrock/${local.name}-invocations"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.stack.arn
  # checkov:skip=CKV_AWS_338:Prompt logs are personal data: keep them as short as your evaluation process allows.
}

data "aws_iam_policy_document" "invocation_logging_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["bedrock.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:bedrock:${local.region}:${local.account_id}:*"]
    }
  }
}

resource "aws_iam_role" "invocation_logging" {
  count = var.log_prompts ? 1 : 0

  name                 = "${local.name}-bedrock-invocation-logs"
  assume_role_policy   = data.aws_iam_policy_document.invocation_logging_assume.json
  permissions_boundary = var.permissions_boundary_arn
}

resource "aws_iam_role_policy" "invocation_logging" {
  count = var.log_prompts ? 1 : 0

  name = "write-invocation-logs"
  role = aws_iam_role.invocation_logging[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource = "${aws_cloudwatch_log_group.invocations[0].arn}:*"
    }]
  })
}

resource "aws_bedrock_model_invocation_logging_configuration" "main" {
  count = var.log_prompts ? 1 : 0

  logging_config {
    text_data_delivery_enabled      = true
    embedding_data_delivery_enabled = false
    image_data_delivery_enabled     = false
    video_data_delivery_enabled     = false

    cloudwatch_config {
      log_group_name = aws_cloudwatch_log_group.invocations[0].name
      role_arn       = aws_iam_role.invocation_logging[0].arn
    }
  }

  depends_on = [aws_iam_role_policy.invocation_logging]
}
