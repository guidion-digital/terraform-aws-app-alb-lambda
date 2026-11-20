output "alb_arn" {
  value = aws_lb.this.arn
}

output "alb_dns_name" {
  value = aws_lb.this.dns_name
}

output "alb_zone_id" {
  value = aws_lb.this.zone_id
}

output "alb_security_group_id" {
  description = "Security group of the ALB, e.g. to allow it in other security groups"
  value       = aws_security_group.alb.id
}

output "https_listener_arn" {
  description = "For adding listener rules outside this module"
  value       = aws_lb_listener.https.arn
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
  value = { for k, v in aws_lb_target_group.lambdas : k => v.arn }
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
  value = var.access_logs.enabled ? local.access_logs_bucket : null
}

output "firewall" {
  value = one(module.firewall)
}
