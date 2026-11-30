output "alb_arn" {
  value = aws_lb.this.arn
}

output "alb_dns_name" {
  value = aws_lb.this.dns_name
}

output "alb_zone_id" {
  description = "For Route53 alias records"
  value       = aws_lb.this.zone_id
}

output "security_group_id" {
  description = "Security group of the ALB, e.g. to allow it in other security groups or add egress for IP/instance targets"
  value       = aws_security_group.this.id
}

output "https_listener_arn" {
  description = "For adding listener rules outside this module"
  value       = aws_lb_listener.https.arn
}

output "target_group_arns" {
  value = { for k, v in aws_lb_target_group.these : k => v.arn }
}

output "access_logs_bucket" {
  value = var.access_logs.enabled ? local.access_logs_bucket : null
}

output "firewall" {
  value = one(module.firewall)
}
