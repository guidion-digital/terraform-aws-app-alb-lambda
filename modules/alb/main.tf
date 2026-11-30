# An Application Load Balancer (internal by default), HTTPS only (HTTP redirects),
# reachable only from var.configuration.allowed_cidrs. Requests matching a
# target's conditions are forwarded to it; anything else gets a fixed 404.
#
# Written to be extracted to a standalone helper-alb module later, so it takes
# only plain inputs and knows nothing about the calling module.

terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0.0, < 7.0.0"
    }
  }
}

data "aws_caller_identity" "current" {}

locals {
  # ALB and target group names are limited to 32 characters, and may not end
  # with a hyphen
  alb_name           = trimsuffix(substr(var.name, 0, 32), "-")
  target_group_names = { for k, v in var.targets : k => trimsuffix(substr("${var.name}-${k}", 0, 32), "-") }

  listener_ports = var.configuration.http_redirect ? [443, 80] : [443]

  ingress_rules = merge([for this_port in local.listener_ports : {
    for this_cidr in var.configuration.allowed_cidrs : "${this_port}-${this_cidr}" => {
      port = this_port,
      cidr = this_cidr
    }
  }]...)

  lambda_targets = { for k, v in var.targets : k => v if v.target_type == "lambda" }

  other_target_attachments = merge([for k, v in var.targets : {
    for this_id in v.target_ids : "${k}/${this_id}" => {
      target = k,
      id     = this_id,
      port   = v.port
    }
  } if v.target_type != "lambda"]...)
}

### Security group
#
# Ingress only from the allowed ranges. No egress rules: the ALB invokes Lambda
# targets through the Lambda service, not over the VPC network. IP and instance
# targets need egress to them, which the caller adds via the security_group_id
# output
resource "aws_security_group" "this" {
  name        = "${var.name}-alb"
  description = "ALB for ${var.name}: HTTP(S) from the allowed ranges only"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = "${var.name}-alb" })
}

resource "aws_vpc_security_group_ingress_rule" "this" {
  for_each = local.ingress_rules

  security_group_id = aws_security_group.this.id
  description       = "HTTP${each.value.port == 443 ? "S" : ""} from ${each.value.cidr}"
  ip_protocol       = "tcp"
  from_port         = each.value.port
  to_port           = each.value.port
  cidr_ipv4         = each.value.cidr
  tags              = var.tags
}

### Load balancer
#
resource "aws_lb" "this" {
  name                       = local.alb_name
  load_balancer_type         = "application"
  internal                   = var.configuration.internal
  subnets                    = var.subnet_ids
  security_groups            = [aws_security_group.this.id]
  idle_timeout               = var.configuration.idle_timeout
  drop_invalid_header_fields = var.configuration.drop_invalid_header_fields
  enable_deletion_protection = var.configuration.deletion_protection
  tags                       = var.tags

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

### Listeners
#
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.this.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = var.configuration.ssl_policy
  certificate_arn   = var.certificate_arn
  tags              = var.tags

  default_action {
    type = "fixed-response"

    fixed_response {
      content_type = "text/plain"
      message_body = "Not Found"
      status_code  = "404"
    }
  }
}

resource "aws_lb_listener" "http" {
  count = var.configuration.http_redirect ? 1 : 0

  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"
  tags              = var.tags

  default_action {
    type = "redirect"

    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

### Targets
#
resource "aws_lb_target_group" "these" {
  for_each = var.targets

  name        = local.target_group_names[each.key]
  target_type = each.value.target_type
  tags        = var.tags

  # Lambda target groups take none of these
  vpc_id   = each.value.target_type == "lambda" ? null : var.vpc_id
  port     = each.value.target_type == "lambda" ? null : each.value.port
  protocol = each.value.target_type == "lambda" ? null : each.value.protocol

  lambda_multi_value_headers_enabled = each.value.target_type == "lambda" ? each.value.multi_value_headers_enabled : null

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
      error_message = "Target group names (\"<name>-<target key>\", cut to 32 characters) collide. Shorten the name or the target keys."
    }
  }
}

# Only this target group may invoke the Lambda (alias/version). The ALB refuses
# to register a Lambda target until this exists
resource "aws_lambda_permission" "these" {
  for_each = local.lambda_targets

  statement_id  = "AllowALB-${each.key}"
  action        = "lambda:InvokeFunction"
  function_name = each.value.lambda.function_name
  qualifier     = each.value.lambda.qualifier
  principal     = "elasticloadbalancing.amazonaws.com"
  source_arn    = aws_lb_target_group.these[each.key].arn
}

resource "aws_lb_target_group_attachment" "lambdas" {
  for_each = local.lambda_targets

  target_group_arn = aws_lb_target_group.these[each.key].arn
  target_id        = each.value.lambda.arn

  depends_on = [aws_lambda_permission.these]
}

resource "aws_lb_target_group_attachment" "others" {
  for_each = local.other_target_attachments

  target_group_arn = aws_lb_target_group.these[each.value.target].arn
  target_id        = each.value.id
  port             = each.value.port
}

resource "aws_lb_listener_rule" "these" {
  for_each = var.targets

  listener_arn = aws_lb_listener.https.arn
  priority     = each.value.priority
  tags         = var.tags

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.these[each.key].arn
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

  # Don't route to a target group before its targets are registered
  depends_on = [aws_lb_target_group_attachment.lambdas, aws_lb_target_group_attachment.others]
}

### Optional WAF
#
module "firewall" {
  count = var.firewall_configuration != null ? 1 : 0

  source  = "guidion-digital/helper-firewall/aws"
  version = "0.0.1"

  scope                  = "REGIONAL"
  application_name       = "${var.name}-alb"
  resource_arn           = aws_lb.this.arn
  firewall_configuration = var.firewall_configuration
  tags                   = var.tags
}

### Access logs
#
# Created only when logging is enabled and no bucket was given. The logs hold
# client IPs (personal data), so they expire
locals {
  create_access_logs_bucket = var.access_logs.enabled && var.access_logs.bucket == null

  # Bucket names are limited to 63 characters
  access_logs_bucket = local.create_access_logs_bucket ? "${trimsuffix(substr(var.name, 0, 41), "-")}-alb-logs-${data.aws_caller_identity.current.account_id}" : var.access_logs.bucket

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
  tags          = var.tags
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
