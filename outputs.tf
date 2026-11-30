output "alb_arn" {
  value = module.alb.alb_arn
}

output "alb_dns_name" {
  value = module.alb.alb_dns_name
}

output "alb_zone_id" {
  value = module.alb.alb_zone_id
}

output "alb_security_group_id" {
  description = "Security group of the ALB, e.g. to allow it in other security groups"
  value       = module.alb.security_group_id
}

output "https_listener_arn" {
  description = "For adding listener rules outside this module"
  value       = module.alb.https_listener_arn
}

output "certificate_arn" {
  value = local.certificate_arn
}

output "domains" {
  description = "Domains pointed at the ALB"
  value       = local.domains
}

output "urls" {
  value = [for this_domain in local.domains : "https://${this_domain}"]
}

output "target_group_arns" {
  value = module.alb.target_group_arns
}

output "lambdas" {
  description = "All helper-lambda outputs, per Lambda key"
  value       = module.lambdas
}

output "lambda_arns" {
  value = { for k, v in module.lambdas : k => v.lambda_arn }
}

output "lambda_function_names" {
  value = { for k, v in module.lambdas : k => v.lambda_function_name }
}

output "event_triggers" {
  description = "SQS event source mapping UUIDs and EventBridge rule ARNs, per Lambda key"
  value       = module.event_triggers
}

output "access_logs_bucket" {
  value = module.alb.access_logs_bucket
}

output "firewall" {
  value = module.alb.firewall
}
