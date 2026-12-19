# Runs offline: `terraform test` in stack/ needs no AWS account.
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "000000000000" }
  }
  mock_data "aws_region" {
    defaults = { region = "eu-west-1" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_cloudfront_cache_policy" {
    defaults = { id = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad" }
  }
  mock_data "aws_cloudfront_origin_request_policy" {
    defaults = { id = "b689b0a8-53d0-40ab-baf2-68738e2966ac" }
  }
  # Resources whose ARN or URL another resource validates or parses when the mock is applied.
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::000000000000:role/mock" }
  }
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:eu-west-1:000000000000:key/mock" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:eu-west-1:000000000000:log-group:mock" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::mock", bucket_regional_domain_name = "mock.s3.eu-west-1.amazonaws.com" }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:eu-west-1:000000000000:secret:acme-dev/form/hmac-key-AbCdEf" }
  }
  mock_resource "aws_cloudfront_key_value_store" {
    defaults = { arn = "arn:aws:cloudfront::000000000000:key-value-store/0b1d2c3e-1111-2222-3333-444455556666" }
  }
  mock_resource "aws_cloudfront_function" {
    defaults = { arn = "arn:aws:cloudfront::000000000000:function/mock" }
  }
  mock_resource "aws_cloudfront_distribution" {
    defaults = { arn = "arn:aws:cloudfront::000000000000:distribution/EMOCK", domain_name = "d111111abcdef8.cloudfront.net" }
  }
  mock_resource "aws_lambda_function_url" {
    defaults = { function_url = "https://mockid.lambda-url.eu-west-1.on.aws/" }
  }
  mock_resource "aws_wafv2_web_acl" {
    defaults = { arn = "arn:aws:wafv2:us-east-1:000000000000:global/webacl/mock/0" }
  }
}

mock_provider "archive" {}

mock_provider "random" {}

variables {
  project     = "acme"
  environment = "dev"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = aws_s3_bucket.site.bucket == "acme-dev-site-000000000000"
    error_message = "site bucket must be <project>-<env>-site-<account>"
  }
  assert {
    condition     = aws_s3_bucket.submissions.bucket == "acme-dev-submissions-000000000000"
    error_message = "submissions bucket must be <project>-<env>-submissions-<account>"
  }
  assert {
    condition     = aws_lambda_function.form.function_name == "acme-dev-form"
    error_message = "function name must be <project>-<env>-form"
  }
  assert {
    condition     = aws_cloudfront_key_value_store.site.name == "acme-dev-site"
    error_message = "key value store must be <project>-<env>-site"
  }
}

run "origin_is_private" {
  command = apply

  assert {
    condition = alltrue([
      aws_s3_bucket_public_access_block.site.block_public_acls,
      aws_s3_bucket_public_access_block.site.block_public_policy,
      aws_s3_bucket_public_access_block.site.ignore_public_acls,
      aws_s3_bucket_public_access_block.site.restrict_public_buckets,
    ])
    error_message = "the site bucket must block every kind of public access"
  }
  assert {
    condition     = alltrue([for o in aws_cloudfront_distribution.site.origin : o.origin_access_control_id != null && o.origin_access_control_id != ""])
    error_message = "every origin must be reached through Origin Access Control"
  }
  assert {
    condition     = aws_cloudfront_origin_access_control.site.signing_behavior == "always" && aws_cloudfront_origin_access_control.form.origin_access_control_origin_type == "lambda"
    error_message = "CloudFront must sign every request to S3 and to the function URL"
  }
  assert {
    condition     = aws_lambda_function_url.form.authorization_type == "AWS_IAM"
    error_message = "the function URL must require SigV4 so it is useless without CloudFront"
  }
  assert {
    condition = (
      aws_lambda_permission.cloudfront_url.principal == "cloudfront.amazonaws.com" &&
      aws_lambda_permission.cloudfront_url.source_arn == aws_cloudfront_distribution.site.arn &&
      aws_lambda_permission.cloudfront_invoke.source_arn == aws_cloudfront_distribution.site.arn &&
      aws_lambda_permission.cloudfront_invoke.invoked_via_function_url
    )
    error_message = "only this distribution may invoke the function, and only through its URL"
  }
}

run "edge_serves_the_live_release" {
  command = apply

  assert {
    condition     = aws_cloudfront_function.pages.runtime == "cloudfront-js-2.0" && contains(aws_cloudfront_function.pages.key_value_store_associations, aws_cloudfront_key_value_store.site.arn)
    error_message = "the pages function must run on cloudfront-js-2.0 with the release store attached"
  }
  assert {
    condition     = strcontains(aws_cloudfront_function.pages.code, "cf.kvs('0b1d2c3e-1111-2222-3333-444455556666')") && strcontains(aws_cloudfront_function.pages.code, "'/releases/' + release + uri")
    error_message = "the function must read the live release from the store and rewrite to releases/<id>/"
  }
  assert {
    condition     = aws_cloudfrontkeyvaluestore_key.release.key == "release" && aws_cloudfrontkeyvaluestore_key.release.value == "initial"
    error_message = "the store must start with the initial release"
  }
  assert {
    condition     = one(aws_cloudfront_distribution.site.default_cache_behavior[0].function_association).event_type == "viewer-request"
    error_message = "the rewrite must run before the cache lookup (viewer-request), so the release is part of the cache key"
  }
}

run "assets_cached_long_html_revalidated" {
  command = plan

  assert {
    condition     = aws_cloudfront_cache_policy.assets.min_ttl == 31536000 && aws_cloudfront_cache_policy.assets.max_ttl == 31536000
    error_message = "hashed assets must be cached for a year at the edge"
  }
  assert {
    condition     = aws_cloudfront_cache_policy.pages.max_ttl == 3600 && aws_cloudfront_cache_policy.pages.min_ttl == 0
    error_message = "pages must not stay at the edge longer than html_edge_ttl_seconds"
  }
  assert {
    condition     = one(one(aws_cloudfront_response_headers_policy.site["assets"].custom_headers_config).items).value == "public, max-age=31536000, immutable"
    error_message = "browsers must cache hashed assets for a year, immutable"
  }
  assert {
    condition     = one(one(aws_cloudfront_response_headers_policy.site["pages"].custom_headers_config).items).value == "no-cache"
    error_message = "browsers must revalidate pages on every visit"
  }
  assert {
    condition     = one([for b in aws_cloudfront_distribution.site.ordered_cache_behavior : b.path_pattern if b.target_origin_id == "form"]) == "/api/*"
    error_message = "the form must be served under /api/* on the same domain"
  }
}

run "tls_and_security_headers" {
  command = plan

  variables {
    aliases                    = ["www.example.com"]
    cloudfront_certificate_arn = "arn:aws:acm:us-east-1:000000000000:certificate/mock"
  }

  assert {
    condition     = aws_cloudfront_distribution.site.viewer_certificate[0].minimum_protocol_version == "TLSv1.2_2021"
    error_message = "viewers must use TLS 1.2 or newer with a custom certificate"
  }
  assert {
    condition     = aws_cloudfront_distribution.site.default_cache_behavior[0].viewer_protocol_policy == "redirect-to-https"
    error_message = "plain HTTP must be redirected"
  }
  assert {
    condition     = aws_cloudfront_response_headers_policy.site["pages"].security_headers_config[0].strict_transport_security[0].access_control_max_age_sec >= 31536000
    error_message = "HSTS must be at least one year"
  }
  assert {
    condition     = aws_lambda_function.form.environment[0].variables.ALLOWED_ORIGINS == "https://www.example.com"
    error_message = "the form must only accept posts from the site's own domain"
  }
}

run "form_has_no_secret_in_config" {
  command = apply

  assert {
    condition     = keys(aws_lambda_function.form.environment[0].variables) == tolist(["ALLOWED_ORIGINS", "CHALLENGE_MAX_NUMBER", "HMAC_SECRET_ARN", "SUBMISSIONS_BUCKET"])
    error_message = "the function environment must hold names and settings only"
  }
  assert {
    condition     = startswith(aws_lambda_function.form.environment[0].variables.HMAC_SECRET_ARN, "arn:aws:secretsmanager:")
    error_message = "the HMAC key must be referenced by ARN and read at runtime"
  }
  assert {
    condition     = aws_secretsmanager_secret_version.hmac.secret_string_wo_version == 1 && aws_secretsmanager_secret_version.hmac.secret_string == null
    error_message = "the HMAC key must be written with the write-only argument, never stored in the state"
  }
  assert {
    condition     = aws_lambda_function.form.reserved_concurrent_executions == 5
    error_message = "the form function must be capped"
  }
  assert {
    condition     = one(aws_s3_bucket_lifecycle_configuration.submissions.rule).expiration[0].days == 90
    error_message = "submissions must expire after the retention period"
  }
}

run "waf_limits_the_form" {
  command = plan

  assert {
    condition     = aws_wafv2_web_acl.edge.scope == "CLOUDFRONT" && aws_wafv2_web_acl.edge.region == "us-east-1"
    error_message = "the web ACL must be CloudFront-scoped in us-east-1"
  }
  assert {
    condition     = one([for r in aws_wafv2_web_acl.edge.rule : r.statement[0].rate_based_statement[0].limit if r.name == "rate-limit-form-per-ip"]) == 50
    error_message = "the form must have its own, lower per-IP rate limit"
  }
}

run "prod_protections" {
  command = plan

  variables {
    environment                 = "prod"
    force_destroy               = false
    lambda_reserved_concurrency = 20
    log_retention_days          = 365
  }

  assert {
    condition     = !aws_s3_bucket.site.force_destroy && !aws_s3_bucket.submissions.force_destroy
    error_message = "prod buckets must not be force-destroyed"
  }
  assert {
    condition     = aws_cloudwatch_log_group.form.retention_in_days == 365
    error_message = "prod keeps a year of logs"
  }
}

run "dev_can_be_torn_down" {
  command = plan

  variables {
    force_destroy = true
  }

  assert {
    condition     = aws_s3_bucket.site.force_destroy && aws_s3_bucket.submissions.force_destroy
    error_message = "force_destroy must reach both buckets"
  }
}

run "roles_carry_the_permissions_boundary_when_given" {
  command = plan

  variables {
    permissions_boundary_arn = "arn:aws:iam::000000000000:policy/acme-ci-boundary"
  }

  assert {
    condition     = aws_iam_role.form.permissions_boundary == "arn:aws:iam::000000000000:policy/acme-ci-boundary"
    error_message = "the function role must carry the CI permissions boundary"
  }
}

run "rejects_certificate_outside_us_east_1" {
  command = plan

  variables {
    cloudfront_certificate_arn = "arn:aws:acm:eu-west-1:000000000000:certificate/mock"
  }

  expect_failures = [var.cloudfront_certificate_arn]
}

run "rejects_bad_assets_path" {
  command = plan

  variables {
    assets_path = "assets"
  }

  expect_failures = [var.assets_path]
}

run "rejects_bad_project_name" {
  command = plan

  variables {
    project = "Acme_Corp"
  }

  expect_failures = [var.project]
}
