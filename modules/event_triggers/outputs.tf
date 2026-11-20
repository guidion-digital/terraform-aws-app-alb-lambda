output "event_source_mapping_uuids" {
  description = "Map of SQS mapping key (queue as given) to event source mapping UUID"
  value       = { for k, v in aws_lambda_event_source_mapping.sqs : k => v.uuid }
}

output "rule_arns" {
  description = "Map of rule key to EventBridge rule ARN"
  value       = { for k, v in aws_cloudwatch_event_rule.these : k => v.arn }
}
