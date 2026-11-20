variable "function_name" {
  description = "Name of the Lambda function. Also the prefix of the EventBridge rule names"
  type        = string
}

variable "target_arn" {
  description = "ARN to invoke: the alias ARN when versions are published, the function ARN otherwise"
  type        = string
}

variable "qualifier" {
  description = "Alias the permissions are for. Must match target_arn (null when target_arn is the unqualified function)"
  type        = string
  default     = null
}

variable "sqs" {
  description = "Map of SQS event source mappings, keyed by a name known at plan time (e.g. the queue name)"

  type = map(object({
    arn                                = string,
    enabled                            = optional(bool, true),
    batch_size                         = optional(number, 1),
    maximum_batching_window_in_seconds = optional(number),
    maximum_concurrency                = optional(number),
    report_batch_item_failures         = optional(bool, false)
  }))

  default = {}
}

variable "rules" {
  description = "Map of EventBridge rules, keyed by a name suffix. Exactly one of schedule_expression (rate() or cron()) and event_pattern must be set"

  type = map(object({
    schedule_expression = optional(string),
    event_pattern       = optional(string),
    input               = optional(string),
    description         = optional(string),
    enabled             = optional(bool, true)
  }))

  default = {}

  validation {
    condition     = alltrue([for k, v in var.rules : (v.schedule_expression == null) != (v.event_pattern == null)])
    error_message = "Each rule needs exactly one of schedule_expression and event_pattern."
  }

  validation {
    condition     = alltrue([for k, v in var.rules : v.schedule_expression == null ? true : can(regex("^(rate|cron)\\(.+\\)$", v.schedule_expression))])
    error_message = "schedule_expression must be a rate() or cron() expression."
  }
}

variable "tags" {
  description = "Tags to apply to all resources"
  type        = map(string)
  default     = {}
}
