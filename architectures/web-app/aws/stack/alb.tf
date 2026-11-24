# Internet-facing ALB that only CloudFront can use: the security group admits the CloudFront origin-facing
# prefix list, and the listener forwards /api/* only when the origin-verify header matches.

data "aws_ec2_managed_prefix_list" "cloudfront" {
  name = "com.amazonaws.global.cloudfront.origin-facing"
}

resource "aws_security_group" "alb" {
  name        = "${local.name}-alb"
  description = "API load balancer, reachable from CloudFront origin servers only"
  vpc_id      = aws_vpc.main.id
}

resource "aws_vpc_security_group_ingress_rule" "alb_from_cloudfront" {
  security_group_id = aws_security_group.alb.id
  description       = "CloudFront origin-facing servers"
  prefix_list_id    = data.aws_ec2_managed_prefix_list.cloudfront.id
  ip_protocol       = "tcp"
  from_port         = local.alb_port
  to_port           = local.alb_port
}

resource "aws_vpc_security_group_egress_rule" "alb_to_api" {
  security_group_id            = aws_security_group.alb.id
  description                  = "Forward to the API tasks"
  referenced_security_group_id = aws_security_group.api.id
  ip_protocol                  = "tcp"
  from_port                    = var.api_port
  to_port                      = var.api_port
}

resource "aws_lb" "api" {
  name                       = "${local.short_name}-api"
  load_balancer_type         = "application"
  internal                   = false
  subnets                    = aws_subnet.public[*].id
  security_groups            = [aws_security_group.alb.id]
  drop_invalid_header_fields = true
  enable_deletion_protection = var.deletion_protection
  idle_timeout               = 60

  # checkov:skip=CKV2_AWS_20:HTTP is used only when no ALB certificate is given (origin_https); see the README.
  # checkov:skip=CKV2_AWS_28:WAF runs at CloudFront, the only path that reaches this ALB.
  # checkov:skip=CKV_AWS_91:Point access logs at your central SSE-S3 log bucket; requests are already logged at CloudFront.
  # checkov:skip=CKV_AWS_150:Deletion protection follows var.deletion_protection (on in prod).
}

resource "aws_lb_target_group" "api" {
  name                 = "${local.short_name}-api"
  vpc_id               = aws_vpc.main.id
  target_type          = "ip"
  protocol             = "HTTP"
  port                 = var.api_port
  deregistration_delay = 30

  health_check {
    path                = var.api_health_check_path
    matcher             = "200-399"
    interval            = 15
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  # checkov:skip=CKV_AWS_378:TLS ends at the ALB; ALB to task is plain HTTP inside the VPC, limited by security groups. Add TLS in the container if your rules require encryption in transit inside the VPC.
}

resource "aws_lb_listener" "api" {
  load_balancer_arn = aws_lb.api.arn
  port              = local.alb_port
  protocol          = local.origin_https ? "HTTPS" : "HTTP"
  certificate_arn   = local.origin_https ? var.alb_certificate_arn : null
  ssl_policy        = local.origin_https ? "ELBSecurityPolicy-TLS13-1-2-Res-2021-06" : null

  # Anything that is not CloudFront with the right header gets a 403.
  default_action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      message_body = "forbidden"
      status_code  = "403"
    }
  }

  # checkov:skip=CKV_AWS_2:HTTPS when alb_certificate_arn/alb_origin_domain_name are set; HTTP only as an explicit fallback (see README).
  # checkov:skip=CKV_AWS_103:Same as above: TLS 1.3/1.2 policy is applied when the listener is HTTPS.
}

resource "aws_lb_listener_rule" "api" {
  listener_arn = aws_lb_listener.api.arn
  priority     = 10

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.api.arn
  }

  condition {
    path_pattern {
      values = ["/api/*"]
    }
  }

  condition {
    http_header {
      http_header_name = "X-Origin-Verify"
      values           = [random_password.origin_verify.result]
    }
  }
}
