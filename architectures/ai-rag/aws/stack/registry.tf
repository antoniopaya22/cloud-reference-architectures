# One repository per workload, immutable tags, scanned on push, encrypted with the stack key.
# Build and push both images (README → Deploy) before the first full apply: Lambda checks its image exists.

resource "aws_ecr_repository" "app" {
  for_each = toset(["orchestrator", "ingest"])

  name                 = "${local.name}/${each.key}"
  image_tag_mutability = "IMMUTABLE"
  force_delete         = !var.deletion_protection

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "KMS"
    kms_key         = aws_kms_key.stack.arn
  }
}

resource "aws_ecr_lifecycle_policy" "app" {
  for_each = aws_ecr_repository.app

  repository = each.value.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the last 20 images"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 20 }
      action       = { type = "expire" }
    }]
  })
}

# Lambda pulls the ingestion image with its service principal, limited to this stack's function.
data "aws_iam_policy_document" "ingest_repository" {
  statement {
    sid     = "LambdaPull"
    actions = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
    condition {
      test     = "StringLike"
      variable = "aws:sourceArn"
      values   = ["arn:aws:lambda:${local.region}:${local.account_id}:function:${local.name}-ingest"]
    }
  }
}

resource "aws_ecr_repository_policy" "ingest" {
  repository = aws_ecr_repository.app["ingest"].name
  policy     = data.aws_iam_policy_document.ingest_repository.json
}

# The collector sidecar comes from ECR Public through the account's pull-through cache (no NAT needed).
resource "aws_ecr_pull_through_cache_rule" "ecr_public" {
  count = var.create_ecr_public_cache_rule ? 1 : 0

  ecr_repository_prefix = var.ecr_public_cache_prefix
  upstream_registry_url = "public.ecr.aws"
}

locals {
  registry             = "${local.account_id}.dkr.ecr.${local.region}.amazonaws.com"
  orchestrator_image   = "${aws_ecr_repository.app["orchestrator"].repository_url}:${var.orchestrator_image_tag}"
  ingest_image         = "${aws_ecr_repository.app["ingest"].repository_url}:${var.ingest_image_tag}"
  otel_collector_image = startswith(var.otel_collector_image, "public.ecr.aws/") ? "${local.registry}/${var.ecr_public_cache_prefix}/${trimprefix(var.otel_collector_image, "public.ecr.aws/")}" : var.otel_collector_image
}
