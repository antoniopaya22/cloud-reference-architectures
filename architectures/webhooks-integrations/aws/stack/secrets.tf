# One signing secret per provider. Terraform creates it with a random value that never reaches the state
# (ephemeral password, write-only argument); in practice you replace the value with the secret the provider
# issues, and Terraform leaves it alone until signing_secret_version changes.
#
# The value may hold several secrets separated by spaces: the first is current, the others are still accepted.
# That is how a rotation works without rejecting events signed with the previous secret (see README).

ephemeral "random_password" "signing" {
  for_each = var.webhook_providers

  length  = 48
  special = false
}

resource "aws_secretsmanager_secret" "signing" {
  for_each = var.webhook_providers

  name                    = "${local.name}/webhooks/${each.key}"
  description             = "HMAC signing secret(s) of ${each.key} webhooks, read only by the receiver"
  kms_key_id              = aws_kms_key.stack.arn
  recovery_window_in_days = var.deletion_protection ? 30 : 7

  # checkov:skip=CKV2_AWS_57:The provider issues the signing secret and the rotation happens in its console (new value added next to the old one, see README); a rotation Lambda could not change it on the provider's side.
}

resource "aws_secretsmanager_secret_version" "signing" {
  for_each = var.webhook_providers

  secret_id                = aws_secretsmanager_secret.signing[each.key].id
  secret_string_wo         = ephemeral.random_password.signing[each.key].result
  secret_string_wo_version = var.signing_secret_version
}
