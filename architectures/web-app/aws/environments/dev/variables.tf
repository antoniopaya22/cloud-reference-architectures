variable "aws_account_id" {
  description = "The only account this root may touch; protects against applying with the wrong credentials."
  type        = string
}

variable "region" {
  description = "AWS region."
  type        = string
  default     = "eu-west-1"
}

variable "project" {
  description = "Short project name."
  type        = string
  default     = "acme"
}

variable "repository" {
  description = "Repository that owns this stack, recorded in the tags."
  type        = string
  default     = "github.com/acme/web-app"
}

variable "api_image" {
  description = "Image of the first API revision; CI deploys the next ones."
  type        = string
  default     = "public.ecr.aws/nginx/nginx:stable-alpine"
}

variable "aliases" {
  description = "Custom domain names for CloudFront (needs cloudfront_certificate_arn)."
  type        = list(string)
  default     = []
}

variable "cloudfront_certificate_arn" {
  description = "ACM certificate in us-east-1 covering aliases."
  type        = string
  default     = null
}

variable "alb_certificate_arn" {
  description = "ACM certificate in this region for alb_origin_domain_name; enables HTTPS from CloudFront to the ALB."
  type        = string
  default     = null
}

variable "alb_origin_domain_name" {
  description = "DNS name pointed at the ALB (see the alb_dns_name output)."
  type        = string
  default     = null
}

variable "permissions_boundary_arn" {
  description = "Permissions boundary passed to the stack. Required when the CI deploy role comes from architectures/iam-keyless-ci/aws with require_boundary_on_new_roles = true."
  type        = string
  default     = null
}
