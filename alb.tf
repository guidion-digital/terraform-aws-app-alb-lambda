# The front door: modules/alb, with a target per Lambda that has an alb block.
# The certificate and DNS records (dns.tf) stay here, since they need this
# module's provider aliases.

### Certificate
#
data "aws_region" "requester" {
  provider = aws.requester_external

  lifecycle {
    postcondition {
      condition     = var.acm_certificate_arn != null || self.region == data.aws_region.current.region
      error_message = "The aws.requester_external provider must be in the ALB's region (${data.aws_region.current.region}), since the certificate it creates is attached to the listener. It is in ${self.region}."
    }
  }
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

### Load balancer
#
module "alb" {
  source = "./modules/alb"

  name                   = var.application_name
  vpc_id                 = var.vpc_config.vpc_id
  subnet_ids             = var.vpc_config.alb_subnet_ids
  certificate_arn        = local.certificate_arn
  configuration          = var.alb_configuration
  access_logs            = var.access_logs
  firewall_configuration = var.firewall_configuration
  tags                   = local.tags

  targets = { for this_key, this_lambda in var.lambdas : this_key => {
    priority                    = this_lambda.alb.priority
    path_patterns               = this_lambda.alb.path_patterns
    host_headers                = this_lambda.alb.host_headers
    http_request_methods        = this_lambda.alb.http_request_methods
    multi_value_headers_enabled = this_lambda.alb.multi_value_headers_enabled
    health_check                = this_lambda.alb.health_check
    target_type                 = "lambda"

    # The alias (when publishing versions), same as the other triggers
    lambda = {
      function_name = module.lambdas[this_key].lambda_function_name
      arn           = module.lambdas[this_key].lambda_arn_for_permission
      qualifier     = local.lambdas[this_key].publish_version ? local.lambdas[this_key].latest_version_alias : null
    }
  } if this_lambda.alb != null }
}
