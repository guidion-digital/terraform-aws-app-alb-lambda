module "these_tags" {
  source  = "cloudposse/label/null"
  version = "0.25.0"

  namespace = var.project
  name      = var.application_name
  delimiter = "-"

  tags = {
    "Terraform"   = "true",
    "Module"      = "app-alb-lambda",
    "project"     = var.project,
    "application" = var.application_name,
    "stage"       = var.stage
  }
}

data "aws_region" "current" {}
data "aws_caller_identity" "current" {}

locals {
  # Remove the 'Name' tag, because it's confusing when the resource name isn't
  # actually this
  tags = { for k, v in module.these_tags.tags : k => v if k != "Name" }

  lambda_subnet_ids = coalesce(var.vpc_config.lambda_subnet_ids, var.vpc_config.alb_subnet_ids)

  # Resolve each Lambda against var.common_lambda_configuration. Values set on the
  # Lambda win. Environments are merged, the Lambda's values winning on conflicts
  lambdas = { for this_key, this_lambda in var.lambdas : this_key => {
    function_name        = "${var.application_name}-${this_key}",
    runtime              = coalesce(this_lambda.runtime, var.common_lambda_configuration.runtime),
    handler              = coalesce(this_lambda.handler, var.common_lambda_configuration.handler),
    publish_version      = coalesce(this_lambda.publish_version, var.common_lambda_configuration.publish_version, true),
    latest_version_alias = coalesce(this_lambda.latest_version_alias, var.common_lambda_configuration.latest_version_alias, "live"),

    environment = merge(
      coalesce(var.common_lambda_configuration.environment, {}),
      coalesce(this_lambda.environment, {})
    ),

    reserved_concurrent_executions = this_lambda.reserved_concurrent_executions != null ? this_lambda.reserved_concurrent_executions : var.common_lambda_configuration.reserved_concurrent_executions,
    memory_size                    = this_lambda.memory_size != null ? this_lambda.memory_size : var.common_lambda_configuration.memory_size,
    timeout                        = this_lambda.timeout != null ? this_lambda.timeout : var.common_lambda_configuration.timeout,

    source_dir           = this_lambda.source_dir,
    role_arn             = this_lambda.role_arn,
    vpc_enabled          = this_lambda.vpc_enabled,
    security_group_rules = this_lambda.security_group_rules,

    # helper-lambda generates an OpenAPI paths spec from these. There's no API
    # Gateway here, so there are none
    endpoints = {},

    vpc_config = this_lambda.vpc_enabled ? {
      vpc_id             = [var.vpc_config.vpc_id],
      subnet_ids         = coalesce(this_lambda.vpc_config.subnet_ids, local.lambda_subnet_ids),
      security_group_ids = this_lambda.vpc_config.security_group_ids
    } : {}
  } }
}

# We create the log groups ourselves, so that the subscription filters below can
# be attached. There's deliberately no depends_on from module.lambdas to these: a
# module-level depends_on defers the helper's archive_file to apply time whenever
# a log group changes, which would make every Lambda show an update. Nothing can
# invoke a Lambda (and create its group first) before its triggers exist anyway
resource "aws_cloudwatch_log_group" "lambdas" {
  for_each = local.lambdas

  name              = "/aws/lambda/${each.value.function_name}"
  retention_in_days = var.log_retention_in_days
  tags              = local.tags
}

resource "aws_cloudwatch_log_subscription_filter" "lambda_promtail_logfilter" {
  for_each = var.grafana_promtail_lambda_arn != null ? aws_cloudwatch_log_group.lambdas : {}

  name            = "lambda_promtail_logfilter_${each.value.name}"
  log_group_name  = each.value.name
  destination_arn = var.grafana_promtail_lambda_arn
  filter_pattern  = ""
}

module "lambdas" {
  source  = "guidion-digital/helper-lambda/aws"
  version = "~> 1.0"

  for_each = local.lambdas

  # Also names the zip file the helper writes, so it must be unique per caller
  name             = each.value.function_name
  application_name = var.application_name
  specification    = each.value
  tags             = local.tags
}

### Event sources other than the ALB (which is in alb.tf)
#
locals {
  lambda_triggers = { for this_key, this_lambda in var.lambdas : this_key => {
    # Decided from lengths only, so it is known at plan time even when queue
    # names aren't
    has_triggers = (
      length(this_lambda.event_triggers.sqs_queues) +
      length(this_lambda.event_triggers.sqs_queue_configuration) +
      length(this_lambda.event_triggers.cloudwatch.schedules) +
      length(this_lambda.event_triggers.cloudwatch.patterns) +
      (this_lambda.event_triggers.cloudwatch.schedule == null ? 0 : 1) +
      (this_lambda.event_triggers.cloudwatch.pattern == null ? 0 : 1)
    ) > 0

    # Keyed by the queue as given (name or ARN), not the resolved ARN, so that
    # the keys don't depend on data sources
    sqs = {
      for this_queue in distinct(concat(this_lambda.event_triggers.sqs_queues, keys(this_lambda.event_triggers.sqs_queue_configuration))) :
      this_queue => merge(
        {
          arn                                = startswith(this_queue, "arn:") ? this_queue : "arn:aws:sqs:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:${this_queue}",
          enabled                            = true,
          batch_size                         = 1,
          maximum_batching_window_in_seconds = null,
          maximum_concurrency                = null,
          report_batch_item_failures         = false
        },
        try(this_lambda.event_triggers.sqs_queue_configuration[this_queue], {})
      )
    }

    rules = merge(
      this_lambda.event_triggers.cloudwatch.schedule == null ? {} : {
        schedule = {
          schedule_expression = this_lambda.event_triggers.cloudwatch.schedule,
          event_pattern       = null,
          input               = null,
          description         = "Schedule for ${local.lambdas[this_key].function_name} Lambda",
          enabled             = true
        }
      },
      this_lambda.event_triggers.cloudwatch.pattern == null ? {} : {
        pattern = {
          schedule_expression = null,
          event_pattern       = this_lambda.event_triggers.cloudwatch.pattern,
          input               = null,
          description         = "Event pattern for ${local.lambdas[this_key].function_name} Lambda",
          enabled             = true
        }
      },
      { for rule_key, rule in this_lambda.event_triggers.cloudwatch.schedules : rule_key => {
        schedule_expression = rule.expression,
        event_pattern       = null,
        input               = rule.input,
        description         = coalesce(rule.description, "Schedule '${rule_key}' for ${local.lambdas[this_key].function_name} Lambda"),
        enabled             = rule.enabled
      } },
      { for rule_key, rule in this_lambda.event_triggers.cloudwatch.patterns : rule_key => {
        schedule_expression = null,
        event_pattern       = rule.pattern,
        input               = rule.input,
        description         = coalesce(rule.description, "Event pattern '${rule_key}' for ${local.lambdas[this_key].function_name} Lambda"),
        enabled             = rule.enabled
      } }
    )
  } }
}

module "event_triggers" {
  source = "./modules/event_triggers"

  for_each = { for k, v in local.lambda_triggers : k => v if v.has_triggers }

  function_name = local.lambdas[each.key].function_name
  # The alias (when publishing versions), so triggers run the published version,
  # same as the ALB. The permissions must use the same qualifier
  target_arn = module.lambdas[each.key].lambda_arn_for_permission
  qualifier  = local.lambdas[each.key].publish_version ? local.lambdas[each.key].latest_version_alias : null
  sqs        = each.value.sqs
  rules      = each.value.rules
  tags       = local.tags
}

### Optional WAF
#
module "firewall" {
  count = var.firewall_configuration != null ? 1 : 0

  source  = "guidion-digital/helper-firewall/aws"
  version = "0.0.1"

  scope                  = "REGIONAL"
  application_name       = "${var.application_name}-alb"
  resource_arn           = aws_lb.this.arn
  firewall_configuration = var.firewall_configuration
  tags                   = local.tags
}
