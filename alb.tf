# The front door: an (internal by default) Application Load Balancer, HTTPS only
# (HTTP redirects), reachable only from var.alb_configuration.allowed_cidrs.
# Requests matching a Lambda's alb conditions are forwarded to it; anything else
# gets a fixed 404.

locals {
  # ALB and target group names are limited to 32 characters, and may not end
  # with a hyphen
  alb_name = trimsuffix(substr(var.application_name, 0, 32), "-")

  alb_lambdas = { for k, v in var.lambdas : k => v.alb if v.alb != null }

  target_group_names = { for k, v in local.alb_lambdas : k => trimsuffix(substr("${var.application_name}-${k}", 0, 32), "-") }

  listener_ports = var.alb_configuration.http_redirect ? [443, 80] : [443]

  ingress_rules = merge([for this_port in local.listener_ports : {
    for this_cidr in var.alb_configuration.allowed_cidrs : "${this_port}-${this_cidr}" => {
      port = this_port,
      cidr = this_cidr
    }
  }]...)
}

### Security group
#
# Ingress only from the allowed ranges. No egress rules: the ALB invokes Lambda
# targets through the Lambda service, not over the VPC network
resource "aws_security_group" "alb" {
  name        = "${var.application_name}-alb"
  description = "ALB for ${var.application_name}: HTTP(S) from the allowed ranges only"
  vpc_id      = var.vpc_config.vpc_id
  tags        = merge(local.tags, { Name = "${var.application_name}-alb" })
}

resource "aws_vpc_security_group_ingress_rule" "alb" {
  for_each = local.ingress_rules

  security_group_id = aws_security_group.alb.id
  description       = "HTTP${each.value.port == 443 ? "S" : ""} from ${each.value.cidr}"
  ip_protocol       = "tcp"
  from_port         = each.value.port
  to_port           = each.value.port
  cidr_ipv4         = each.value.cidr
  tags              = local.tags
}

### Load balancer
#
resource "aws_lb" "this" {
  name                       = local.alb_name
  load_balancer_type         = "application"
  internal                   = var.alb_configuration.internal
  subnets                    = var.vpc_config.alb_subnet_ids
  security_groups            = [aws_security_group.alb.id]
  idle_timeout               = var.alb_configuration.idle_timeout
  drop_invalid_header_fields = var.alb_configuration.drop_invalid_header_fields
  enable_deletion_protection = var.alb_configuration.deletion_protection
  tags                       = local.tags

  dynamic "access_logs" {
    for_each = var.access_logs.enabled ? [1] : []

    content {
      bucket  = local.access_logs_bucket
      prefix  = var.access_logs.prefix
      enabled = true
    }
  }

  # The ALB checks it can write to the bucket when logging is enabled
  depends_on = [aws_s3_bucket_policy.access_logs]
}

### Certificate
#
data "aws_region" "requester" {
  provider = aws.requester_external
}

module "acm_validations" {
  count = var.acm_certificate_arn == null ? 1 : 0

  source  = "guidion-digital/helper-acm-validation/aws"
  version = "~> 2.0"

  providers = {
    aws.dns_account = aws.dns_account_external
    aws.requester   = aws.requester_external
  }

  parent_zone            = var.parent_zone
  main_subdomain         = local.main_subdomain
  subdomains             = var.subdomains
  parent_zone_in_domains = var.parent_zone_in_domains
  tags                   = local.tags
}

locals {
  certificate_arn = var.acm_certificate_arn != null ? var.acm_certificate_arn : module.acm_validations[0].certificate_arn
}

### Listeners
#
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.this.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = var.alb_configuration.ssl_policy
  certificate_arn   = local.certificate_arn
  tags              = local.tags

  default_action {
    type = "fixed-response"

    fixed_response {
      content_type = "text/plain"
      message_body = "Not Found"
      status_code  = "404"
    }
  }

  lifecycle {
    precondition {
      condition     = var.acm_certificate_arn != null || data.aws_region.requester.region == data.aws_region.current.region
      error_message = "The aws.requester_external provider must be in the ALB's region (${data.aws_region.current.region}), since the certificate it creates is attached to the listener. It is in ${data.aws_region.requester.region}."
    }
  }
}

resource "aws_lb_listener" "http" {
  count = var.alb_configuration.http_redirect ? 1 : 0

  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"
  tags              = local.tags

  default_action {
    type = "redirect"

    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

### Lambda targets
#
resource "aws_lb_target_group" "lambdas" {
  for_each = local.alb_lambdas

  name                               = local.target_group_names[each.key]
  target_type                        = "lambda"
  lambda_multi_value_headers_enabled = each.value.multi_value_headers_enabled
  tags                               = local.tags

  # Lambda target groups have health checks off unless this block is present
  dynamic "health_check" {
    for_each = each.value.health_check.enabled ? [each.value.health_check] : []

    content {
      enabled             = true
      path                = health_check.value.path
      matcher             = health_check.value.matcher
      interval            = health_check.value.interval
      timeout             = health_check.value.timeout
      healthy_threshold   = health_check.value.healthy_threshold
      unhealthy_threshold = health_check.value.unhealthy_threshold
    }
  }

  lifecycle {
    precondition {
      condition     = length(distinct(values(local.target_group_names))) == length(local.target_group_names)
      error_message = "Target group names (\"<application_name>-<lambda key>\", cut to 32 characters) collide. Shorten application_name or the Lambda keys."
    }
  }
}

# Only this target group may invoke the Lambda (alias)
resource "aws_lambda_permission" "alb" {
  for_each = local.alb_lambdas

  statement_id  = "AllowALB"
  action        = "lambda:InvokeFunction"
  function_name = local.lambdas[each.key].function_name
  qualifier     = local.lambdas[each.key].publish_version ? local.lambdas[each.key].latest_version_alias : null
  principal     = "elasticloadbalancing.amazonaws.com"
  source_arn    = aws_lb_target_group.lambdas[each.key].arn

  depends_on = [module.lambdas]
}

resource "aws_lb_target_group_attachment" "lambdas" {
  for_each = local.alb_lambdas

  target_group_arn = aws_lb_target_group.lambdas[each.key].arn
  target_id        = module.lambdas[each.key].lambda_arn_for_permission

  depends_on = [aws_lambda_permission.alb]
}

resource "aws_lb_listener_rule" "lambdas" {
  for_each = local.alb_lambdas

  listener_arn = aws_lb_listener.https.arn
  priority     = each.value.priority
  tags         = local.tags

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.lambdas[each.key].arn
  }

  dynamic "condition" {
    for_each = length(each.value.path_patterns) > 0 ? [each.value.path_patterns] : []

    content {
      path_pattern {
        values = condition.value
      }
    }
  }

  dynamic "condition" {
    for_each = length(each.value.host_headers) > 0 ? [each.value.host_headers] : []

    content {
      host_header {
        values = condition.value
      }
    }
  }

  dynamic "condition" {
    for_each = length(each.value.http_request_methods) > 0 ? [each.value.http_request_methods] : []

    content {
      http_request_method {
        values = condition.value
      }
    }
  }

  depends_on = [aws_lb_target_group_attachment.lambdas]
}

### Access logs
#
# Created only when logging is enabled and no bucket was given. The logs hold
# client IPs (personal data), so they expire
locals {
  create_access_logs_bucket = var.access_logs.enabled && var.access_logs.bucket == null

  # Bucket names are limited to 63 characters
  access_logs_bucket = local.create_access_logs_bucket ? "${trimsuffix(substr(var.application_name, 0, 41), "-")}-alb-logs-${data.aws_caller_identity.current.account_id}" : var.access_logs.bucket

  access_logs_object_arn = local.create_access_logs_bucket ? (
    var.access_logs.prefix == null ?
    "arn:aws:s3:::${local.access_logs_bucket}/AWSLogs/${data.aws_caller_identity.current.account_id}/*" :
    "arn:aws:s3:::${local.access_logs_bucket}/${var.access_logs.prefix}/AWSLogs/${data.aws_caller_identity.current.account_id}/*"
  ) : null
}

resource "aws_s3_bucket" "access_logs" {
  count = local.create_access_logs_bucket ? 1 : 0

  bucket        = local.access_logs_bucket
  force_destroy = var.access_logs.force_destroy
  tags          = local.tags
}

resource "aws_s3_bucket_public_access_block" "access_logs" {
  count = local.create_access_logs_bucket ? 1 : 0

  bucket                  = aws_s3_bucket.access_logs[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "access_logs" {
  count = local.create_access_logs_bucket ? 1 : 0

  bucket = aws_s3_bucket.access_logs[0].id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "access_logs" {
  count = local.create_access_logs_bucket ? 1 : 0

  bucket = aws_s3_bucket.access_logs[0].id

  rule {
    apply_server_side_encryption_by_default {
      # The only server-side encryption ALB log delivery supports
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "access_logs" {
  count = local.create_access_logs_bucket ? 1 : 0

  bucket = aws_s3_bucket.access_logs[0].id

  rule {
    id     = "expire"
    status = "Enabled"

    filter {}

    expiration {
      days = var.access_logs.expiration_days
    }
  }
}

# Regions launched before August 2022 deliver as a regional ELB account; newer
# ones as the log delivery service. Both are allowed so the module works in either
data "aws_elb_service_account" "this" {
  count = local.create_access_logs_bucket ? 1 : 0
}

data "aws_iam_policy_document" "access_logs" {
  count = local.create_access_logs_bucket ? 1 : 0

  statement {
    sid       = "AlbLogDeliveryLegacyRegions"
    actions   = ["s3:PutObject"]
    resources = [local.access_logs_object_arn]

    principals {
      type        = "AWS"
      identifiers = [data.aws_elb_service_account.this[0].arn]
    }
  }

  statement {
    sid       = "AlbLogDelivery"
    actions   = ["s3:PutObject"]
    resources = [local.access_logs_object_arn]

    principals {
      type        = "Service"
      identifiers = ["logdelivery.elasticloadbalancing.amazonaws.com"]
    }
  }

  statement {
    sid       = "HttpsOnly"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.access_logs[0].arn, "${aws_s3_bucket.access_logs[0].arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "access_logs" {
  count = local.create_access_logs_bucket ? 1 : 0

  bucket = aws_s3_bucket.access_logs[0].id
  policy = data.aws_iam_policy_document.access_logs[0].json

  depends_on = [aws_s3_bucket_public_access_block.access_logs]
}
