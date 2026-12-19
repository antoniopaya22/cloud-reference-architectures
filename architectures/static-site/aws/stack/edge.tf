# CloudFront is the only public entry point: pages and assets from the private bucket, /api/* from the
# form function, WAF in front of both.
#
#   /assets/*   → bucket assets/…                cached a year, immutable
#   /_errors/*  → bucket _errors/…               the 404 page
#   /api/*      → Lambda function URL (OAC)      never cached
#   everything  → CloudFront Function → bucket releases/<live release>/…  (index.html added, /dir → /dir/)

data "aws_cloudfront_cache_policy" "disabled" {
  name = "Managed-CachingDisabled"
}

data "aws_cloudfront_origin_request_policy" "all_viewer_except_host" {
  name = "Managed-AllViewerExceptHostHeader"
}

resource "aws_cloudfront_origin_access_control" "site" {
  name                              = "${local.name}-site"
  description                       = "CloudFront signs every request to the site bucket"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_origin_access_control" "form" {
  name                              = "${local.name}-form"
  description                       = "CloudFront signs every request to the form function URL"
  origin_access_control_origin_type = "lambda"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# --- releases ------------------------------------------------------------------
# The live release is one key in a CloudFront KeyValueStore. Deploying is: upload releases/<id>/, then
# change the key; rolling back is changing it back. Both take effect at every edge within seconds, and
# because the rewritten URI is the cache key, a new release never serves pages cached for the old one.

resource "aws_cloudfront_key_value_store" "site" {
  name    = "${local.name}-site"
  comment = "Live release of the ${local.name} static site"
}

resource "aws_cloudfrontkeyvaluestore_key" "release" {
  key_value_store_arn = aws_cloudfront_key_value_store.site.arn
  key                 = "release"
  value               = var.initial_release

  lifecycle {
    # CI publishes releases with `aws cloudfront-keyvaluestore put-key`; Terraform must not roll them back.
    ignore_changes = [value]
  }
}

resource "aws_cloudfront_function" "pages" {
  name    = "${local.name}-pages"
  runtime = "cloudfront-js-2.0"
  comment = "Serve the live release; add index.html; redirect /dir to /dir/"
  publish = true

  key_value_store_associations = [aws_cloudfront_key_value_store.site.arn]

  code = <<-JS
    import cf from 'cloudfront';

    const kvs = cf.kvs('${element(split("/", aws_cloudfront_key_value_store.site.arn), 1)}');

    function query(qs) {
      const parts = [];
      for (const key in qs) {
        const values = qs[key].multiValue || [qs[key]];
        for (let i = 0; i < values.length; i++) {
          parts.push(key + '=' + values[i].value);
        }
      }
      return parts.length ? '?' + parts.join('&') : '';
    }

    async function handler(event) {
      const request = event.request;
      let uri = request.uri;
      const last = uri.substring(uri.lastIndexOf('/') + 1);

      // /blog → /blog/, like a web server, so relative links in the page resolve correctly.
      if (last !== '' && last.indexOf('.') === -1) {
        return {
          statusCode: 301,
          statusDescription: 'Moved Permanently',
          headers: { location: { value: uri + '/' + query(request.querystring) } },
        };
      }
      if (last === '') {
        uri += 'index.html';
      }

      let release;
      try {
        release = await kvs.get('release');
      } catch (err) {
        return { statusCode: 503, statusDescription: 'Service Unavailable' };
      }
      request.uri = '/releases/' + release + uri;
      return request;
    }
  JS
}

# --- caching -------------------------------------------------------------------

# Hashed assets never change under the same name: a year at the edge and in the browser.
resource "aws_cloudfront_cache_policy" "assets" {
  name        = "${local.name}-assets"
  comment     = "Content-hashed assets: one year"
  min_ttl     = 31536000
  default_ttl = 31536000
  max_ttl     = 31536000

  parameters_in_cache_key_and_forwarded_to_origin {
    enable_accept_encoding_brotli = true
    enable_accept_encoding_gzip   = true

    cookies_config {
      cookie_behavior = "none"
    }
    headers_config {
      header_behavior = "none"
    }
    query_strings_config {
      query_string_behavior = "none"
    }
  }
}

# Pages: kept at the edge for html_edge_ttl_seconds per release; the browser revalidates every time
# (Cache-Control: no-cache in the response headers policy below).
resource "aws_cloudfront_cache_policy" "pages" {
  name        = "${local.name}-pages"
  comment     = "HTML and other unhashed files of one release"
  min_ttl     = 0
  default_ttl = var.html_edge_ttl_seconds
  max_ttl     = var.html_edge_ttl_seconds

  parameters_in_cache_key_and_forwarded_to_origin {
    enable_accept_encoding_brotli = true
    enable_accept_encoding_gzip   = true

    cookies_config {
      cookie_behavior = "none"
    }
    headers_config {
      header_behavior = "none"
    }
    query_strings_config {
      query_string_behavior = "none"
    }
  }
}

# Security headers on every response, plus the Cache-Control the browser should follow for each kind.
locals {
  browser_cache_control = {
    pages  = "no-cache"
    assets = "public, max-age=31536000, immutable"
    api    = null # the function sets no-store itself
  }
}

resource "aws_cloudfront_response_headers_policy" "site" {
  for_each = local.browser_cache_control

  name    = "${local.name}-${each.key}"
  comment = "Security headers (${each.key})"

  security_headers_config {
    strict_transport_security {
      access_control_max_age_sec = 63072000
      include_subdomains         = true
      preload                    = true
      override                   = true
    }
    content_type_options {
      override = true
    }
    frame_options {
      frame_option = "DENY"
      override     = true
    }
    referrer_policy {
      referrer_policy = "strict-origin-when-cross-origin"
      override        = true
    }
    content_security_policy {
      content_security_policy = var.content_security_policy
      override                = true
    }
  }

  dynamic "custom_headers_config" {
    for_each = each.value == null ? [] : [each.value]
    content {
      items {
        header   = "Cache-Control"
        value    = custom_headers_config.value
        override = true
      }
    }
  }

  remove_headers_config {
    items {
      header = "server"
    }
  }
}

# --- distribution --------------------------------------------------------------

resource "aws_cloudfront_distribution" "site" {
  enabled             = true
  comment             = "${local.name} static-site"
  aliases             = var.aliases
  default_root_object = "index.html" # the function maps "/" and "/index.html" to the same object anyway
  http_version        = "http2and3"
  is_ipv6_enabled     = true
  price_class         = var.price_class
  web_acl_id          = aws_wafv2_web_acl.edge.arn

  origin {
    origin_id                = "site"
    domain_name              = aws_s3_bucket.site.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.site.id
  }

  origin {
    origin_id                = "form"
    domain_name              = trimsuffix(trimprefix(aws_lambda_function_url.form.function_url, "https://"), "/")
    origin_access_control_id = aws_cloudfront_origin_access_control.form.id

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  default_cache_behavior {
    target_origin_id           = "site"
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD"]
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = aws_cloudfront_cache_policy.pages.id
    response_headers_policy_id = aws_cloudfront_response_headers_policy.site["pages"].id

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.pages.arn
    }
  }

  ordered_cache_behavior {
    path_pattern               = "${var.assets_path}*"
    target_origin_id           = "site"
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD"]
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = aws_cloudfront_cache_policy.assets.id
    response_headers_policy_id = aws_cloudfront_response_headers_policy.site["assets"].id
  }

  ordered_cache_behavior {
    path_pattern               = "/_errors/*"
    target_origin_id           = "site"
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD"]
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = aws_cloudfront_cache_policy.pages.id
    response_headers_policy_id = aws_cloudfront_response_headers_policy.site["pages"].id
  }

  ordered_cache_behavior {
    path_pattern               = "/api/*"
    target_origin_id           = "form"
    viewer_protocol_policy     = "https-only"
    allowed_methods            = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = data.aws_cloudfront_cache_policy.disabled.id
    origin_request_policy_id   = data.aws_cloudfront_origin_request_policy.all_viewer_except_host.id
    response_headers_policy_id = aws_cloudfront_response_headers_policy.site["api"].id
  }

  # S3 answers 404 for a missing key (the OAC may list the bucket); show the site's own page.
  custom_error_response {
    error_code            = 404
    response_code         = 404
    response_page_path    = "/_errors/404.html"
    error_caching_min_ttl = 60
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = var.cloudfront_certificate_arn == null
    acm_certificate_arn            = var.cloudfront_certificate_arn
    ssl_support_method             = var.cloudfront_certificate_arn == null ? null : "sni-only"
    minimum_protocol_version       = var.cloudfront_certificate_arn == null ? "TLSv1" : "TLSv1.2_2021"
  }

  # checkov:skip=CKV_AWS_174:TLS 1.2 minimum is set when a custom certificate is given; the *.cloudfront.net certificate does not allow choosing.
  # checkov:skip=CKV_AWS_86:Send standard logs (v2) to your central log destination; not created here to keep the stack self-contained.
  # checkov:skip=CKV_AWS_310:One region holds the origin; an S3 origin group needs a replicated bucket in a second region (the high-scale option).
  # checkov:skip=CKV_AWS_374:Geo restriction is a business decision, not a default.
  # checkov:skip=CKV2_AWS_47:The attached web ACL includes AWSManagedRulesKnownBadInputsRuleSet (Log4j rules).
  # checkov:skip=CKV2_AWS_32:Response headers policies are attached to every behaviour; checkov does not resolve the for_each instances.
}
