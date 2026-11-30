# Public records in var.parent_zone (in the DNS account) pointing at the ALB. For
# an internal ALB they resolve to private addresses, so they are only useful from
# networks routed to the VPC.

locals {
  main_subdomain = coalesce(var.main_subdomain, var.application_name)
  main_domain    = var.parent_zone_in_domains ? var.parent_zone : "${local.main_subdomain}.${var.parent_zone}"
  domains        = distinct(concat([local.main_domain], [for this_subdomain in var.subdomains : "${this_subdomain}.${var.parent_zone}"]))
}

data "aws_route53_zone" "this" {
  provider = aws.dns_account_external

  name         = var.parent_zone
  private_zone = false
}

resource "aws_route53_record" "this" {
  for_each = toset(local.domains)

  provider = aws.dns_account_external
  zone_id  = data.aws_route53_zone.this.zone_id
  name     = each.key
  type     = "A"

  alias {
    name                   = module.alb.alb_dns_name
    zone_id                = module.alb.alb_zone_id
    evaluate_target_health = false
  }
}
