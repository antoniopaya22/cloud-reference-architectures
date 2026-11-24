locals {
  name = "${var.project}-${var.environment}"

  # Names limited to 32 characters (ALB, target group) are cut from the same parts.
  short_name = substr(local.name, 0, 24)

  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region
  azs        = slice(data.aws_availability_zones.available.names, 0, 2)

  # Images from ECR Public are pulled through this account's ECR (pull-through cache), so the tasks
  # reach them over the ECR VPC endpoints and need no NAT gateway.
  ecr_registry = "${local.account_id}.dkr.ecr.${local.region}.amazonaws.com"
  api_image = (
    var.ecr_public_cache_prefix != null && startswith(var.api_image, "public.ecr.aws/")
    ? replace(var.api_image, "public.ecr.aws/", "${local.ecr_registry}/${var.ecr_public_cache_prefix}/")
    : var.api_image
  )

  # CloudFront reaches the ALB over HTTPS when a certificate and a DNS name for the ALB are given.
  origin_https = var.alb_certificate_arn != null && var.alb_origin_domain_name != null
  alb_port     = local.origin_https ? 443 : 80
}

data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

data "aws_availability_zones" "available" {
  state = "available"

  # checkov:skip=CKV_AWS_394:Only the first two names are used and the provider returns them sorted, so a new AZ never moves the subnets.
}
