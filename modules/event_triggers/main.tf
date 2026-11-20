# Event sources for a single Lambda: SQS event source mappings and EventBridge
# rules (schedules and event patterns), each with a Lambda permission scoped to
# exactly that rule.
#
# Written to be extracted to a standalone helper-lambda-triggers module later,
# so it takes only plain inputs and knows nothing about the calling module.

terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0.0, < 7.0.0"
    }
  }
}

### SQS
#
# No aws_lambda_permission is needed: the Lambda service polls the queue using
# the function's execution role, which needs sqs:ReceiveMessage, DeleteMessage
# and GetQueueAttributes on the queue
resource "aws_lambda_event_source_mapping" "sqs" {
  for_each = var.sqs

  event_source_arn                   = each.value.arn
  function_name                      = var.target_arn
  enabled                            = each.value.enabled
  batch_size                         = each.value.batch_size
  maximum_batching_window_in_seconds = each.value.maximum_batching_window_in_seconds
  function_response_types            = each.value.report_batch_item_failures ? ["ReportBatchItemFailures"] : null

  dynamic "scaling_config" {
    for_each = each.value.maximum_concurrency != null ? [each.value.maximum_concurrency] : []

    content {
      maximum_concurrency = scaling_config.value
    }
  }

  tags = var.tags
}

### EventBridge (default bus)
#
resource "aws_cloudwatch_event_rule" "these" {
  for_each = var.rules

  name                = "${var.function_name}-${each.key}"
  description         = each.value.description
  schedule_expression = each.value.schedule_expression
  event_pattern       = each.value.event_pattern
  state               = each.value.enabled ? "ENABLED" : "DISABLED"
  tags                = var.tags
}

resource "aws_cloudwatch_event_target" "these" {
  for_each = var.rules

  rule      = aws_cloudwatch_event_rule.these[each.key].name
  target_id = var.function_name
  arn       = var.target_arn
  input     = each.value.input
}

# One permission per rule, each limited to that rule's ARN. The qualifier must
# match what the target invokes, or invocations fail silently (FailedInvocations)
resource "aws_lambda_permission" "these" {
  for_each = var.rules

  statement_id  = "AllowEventBridge-${each.key}"
  action        = "lambda:InvokeFunction"
  function_name = var.function_name
  qualifier     = var.qualifier
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.these[each.key].arn
}
