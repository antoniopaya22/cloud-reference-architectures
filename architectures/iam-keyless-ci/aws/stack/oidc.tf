# GitHub's OIDC issuer. AWS validates token.actions.githubusercontent.com against its own trusted CA
# library, so no thumbprint is configured (thumbprint_list is optional since AWS provider 5.81).
# An account holds a single provider per issuer URL: reuse it when another stack already owns it.
resource "aws_iam_openid_connect_provider" "github" {
  count = var.create_oidc_provider ? 1 : 0

  url            = local.oidc_issuer_url
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_openid_connect_provider" "github" {
  count = var.create_oidc_provider ? 0 : 1
  url   = local.oidc_issuer_url
}
