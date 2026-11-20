variable "stage" {
  description = "Used for naming and tagging certain resources"
  type        = string
}

variable "project" {
  description = "Project (team) responsible for these resources"
  type        = string
}

variable "application_name" {
  description = "Name of the application these resources are tied to. Used as the prefix for all resource names"
  type        = string
}

### DNS and certificate
#
variable "parent_zone" {
  description = "Public zone in which the application's records will be created. The records point at the ALB, which for an internal ALB means private addresses: resolvable from anywhere, reachable only from the networks in var.alb_configuration.allowed_cidrs"
  type        = string
}

variable "main_subdomain" {
  description = "Main subdomain to give the certificate. Defaults to var.application_name"
  type        = string
  default     = null
}

variable "subdomains" {
  description = "Additional subdomains (of var.parent_zone) to add to the certificate and point at the ALB"
  type        = list(string)
  default     = []
}

variable "parent_zone_in_domains" {
  description = "Whether to use var.parent_zone itself as the main domain of the certificate (and point it at the ALB)"
  type        = bool
  default     = false
}

variable "acm_certificate_arn" {
  description = "ARN of an existing certificate, in the ALB's region, to use instead of creating one. It must cover every domain this module points at the ALB"
  type        = string
  default     = null
}

### Network
#
variable "vpc_config" {
  description = "Existing network to deploy into. This module never creates a VPC. alb_subnet_ids are where the ALB's ENIs go (private subnets for an internal ALB). lambda_subnet_ids are used for Lambdas with vpc_enabled = true that don't supply their own subnet_ids, and default to alb_subnet_ids"

  type = object({
    vpc_id            = string,
    alb_subnet_ids    = list(string),
    lambda_subnet_ids = optional(list(string))
  })

  validation {
    condition     = length(var.vpc_config.alb_subnet_ids) >= 2
    error_message = "An ALB needs subnets in at least two availability zones."
  }
}

### Load balancer
#
variable "alb_configuration" {
  description = <<-EOT
    Settings for the load balancer.

    allowed_cidrs is the network policy: only these ranges can reach the listeners.
    It defaults to 0.0.0.0/0. For an internal ALB that means any network routed to
    the VPC; narrow it to the source ranges that should reach the ALB (as seen by the
    VPC, i.e. after any NAT). For a public ALB it means the whole internet.
  EOT

  type = object({
    internal                   = optional(bool, true),
    allowed_cidrs              = optional(list(string), ["0.0.0.0/0"]),
    http_redirect              = optional(bool, true),
    ssl_policy                 = optional(string, "ELBSecurityPolicy-TLS13-1-2-2021-06"),
    idle_timeout               = optional(number, 60),
    deletion_protection        = optional(bool, false),
    drop_invalid_header_fields = optional(bool, true),
  })

  default = {}

  validation {
    condition     = length(var.alb_configuration.allowed_cidrs) > 0
    error_message = "At least one CIDR must be allowed to reach the ALB."
  }
}

variable "access_logs" {
  description = "ALB access logs. They hold client IPs (personal data). If enabled and no bucket is given, one is created with an expiry of expiration_days"

  type = object({
    enabled         = optional(bool, true),
    bucket          = optional(string),
    prefix          = optional(string),
    expiration_days = optional(number, 90),
    force_destroy   = optional(bool, false)
  })

  default = {}
}

variable "firewall_configuration" {
  description = "Attaches a regional WAF to the ALB if any values are supplied. Same shape as in app-apigw-lambda (passed to helper-firewall)"

  type = object({
    default_ruleset_count_mode = optional(bool, false),
    default_ruleset_block_mode = optional(bool, false),

    ip_rate_based_rule = optional(
      object({
        name          = string,
        priority      = number,
        limit         = number,
        action        = optional(string, "count"),
        response_code = optional(number, 403)
      }),

      null
    ),

    ip_rate_url_based_rules = optional(
      list(object({
        name          = string,
        priority      = number,
        limit         = number,
        action        = optional(string, "count"),
        response_code = optional(number, 403),
        search_string = string,
        # EXACTLY, STARTS_WITH, ENDS_WITH, CONTAINS, or CONTAINS_WORD
        positional_constraint = optional(string, "EXACTLY")
      })),
    [])

    whitelist   = optional(list(string), []),
    blocked_ips = optional(list(string), [])

    filtered_header_rule = optional(object({
      header_types  = list(string),
      priority      = number,
      header_value  = string,
      action        = optional(string, "count"),
      search_string = optional(string, "")
      }),

      { "action" : "block",
        "header_types" : [],
        "header_value" : "",
        "priority" : 100,
        "search_string" : ""
      }
    )

    managed_rules = optional(
      list(object({
        name            = string,
        priority        = optional(number, null),
        override_action = optional(string, "count"),
        excluded_rules  = optional(list(string), null),
        vendor_name     = string
      })),

      [
        {
          "excluded_rules" : [],
          "name" : "AWSManagedRulesCommonRuleSet",
          "override_action" : "count",
          "priority" : 10,
          "vendor_name" : "AWS"
        },
        {
          "excluded_rules" : [],
          "name" : "AWSManagedRulesAmazonIpReputationList",
          "override_action" : "count",
          "priority" : 20,
          "vendor_name" : "AWS"
        },
        {
          "excluded_rules" : [],
          "name" : "AWSManagedRulesKnownBadInputsRuleSet",
          "override_action" : "count",
          "priority" : 30,
          "vendor_name" : "AWS"
        },
        {
          "excluded_rules" : [],
          "name" : "AWSManagedRulesSQLiRuleSet",
          "override_action" : "count",
          "priority" : 40, "vendor_name" : "AWS"
        },
        {
          "excluded_rules" : [],
          "name" : "AWSManagedRulesLinuxRuleSet",
          "override_action" : "count",
          "priority" : 50,
          "vendor_name" : "AWS"
        },
        {
          "excluded_rules" : [],
          "name" : "AWSManagedRulesUnixRuleSet",
          "override_action" : "count",
          "priority" : 60, "vendor_name" : "AWS"
        }
    ])
  })

  default = null
}

### Lambdas
#
variable "common_lambda_configuration" {
  description = "Values to apply to all Lambdas in var.lambdas. Values set on a Lambda win, except environment, which is merged"

  type = object({
    runtime                        = optional(string),
    handler                        = optional(string),
    reserved_concurrent_executions = optional(number),
    memory_size                    = optional(number, null),
    timeout                        = optional(number, null),
    environment                    = optional(map(string)),
    publish_version                = optional(bool),
    latest_version_alias           = optional(string),
  })

  default = {}
}

variable "lambdas" {
  description = <<-EOT
    The Lambdas to deploy, keyed by a short name. Each is named "<application_name>-<key>".

    A Lambda can only be invoked by what is configured for it here:
    - alb: a listener rule (path/host/method conditions) forwarding to it
    - event_triggers.sqs_queues / sqs_queue_configuration: SQS event source mappings
    - event_triggers.cloudwatch: EventBridge rules (schedule = rate() or cron(), pattern = event pattern)

    event_triggers keeps the app-apigw-lambda shape (sqs_queues, cloudwatch.schedule,
    cloudwatch.pattern), so blocks can be copied over unchanged. The other fields are additions.
  EOT

  type = map(object({
    publish_version                = optional(bool),
    latest_version_alias           = optional(string),
    vpc_enabled                    = optional(bool, false),
    runtime                        = optional(string),
    source_dir                     = string,
    handler                        = optional(string),
    role_arn                       = string,
    reserved_concurrent_executions = optional(number),
    memory_size                    = optional(number, null),
    timeout                        = optional(number, null),
    environment                    = optional(map(string)),

    vpc_config = optional(object({
      subnet_ids         = optional(list(string)),
      security_group_ids = optional(list(string), [])
    }), {})

    security_group_rules = optional(object({
      egress = optional(map(object({
        protocol  = string,
        cidr      = string,
        from_port = number,
        to_port   = number
        })
      )),
      ingress = optional(map(object({
        protocol  = string,
        cidr      = string,
        from_port = number,
        to_port   = number
        })
      ), {}),
      }
    ), {}),

    alb = optional(object({
      # Listener rule priority (1-50000), unique across all Lambdas
      priority = number,

      # Conditions are ANDed. At least one is required, and AWS allows at most 5
      # values across all of them in a single rule
      path_patterns        = optional(list(string), []),
      host_headers         = optional(list(string), []),
      http_request_methods = optional(list(string), []),

      # If true, the Lambda receives multiValueHeaders/multiValueQueryStringParameters
      # and MUST respond with multiValueHeaders (needed to set multiple cookies)
      multi_value_headers_enabled = optional(bool, false),

      # Lambda health checks cost invocations, so they are off by default
      health_check = optional(object({
        enabled             = optional(bool, false),
        path                = optional(string, "/"),
        matcher             = optional(string, "200"),
        interval            = optional(number, 35),
        timeout             = optional(number, 30),
        healthy_threshold   = optional(number, 5),
        unhealthy_threshold = optional(number, 2)
      }), {})
    })),

    event_triggers = optional(object({
      # Queue names (in this account and region) or full ARNs
      sqs_queues = optional(list(string), []),

      # Per-queue settings, keyed by an entry in sqs_queues (queues only listed
      # here are added too). Unlisted queues get the defaults
      sqs_queue_configuration = optional(map(object({
        enabled                            = optional(bool, true),
        batch_size                         = optional(number, 1),
        maximum_batching_window_in_seconds = optional(number),
        maximum_concurrency                = optional(number),
        report_batch_item_failures         = optional(bool, false)
      })), {}),

      cloudwatch = optional(object({
        # app-apigw-lambda compatible: one rule each, named "<function>-schedule" / "<function>-pattern"
        schedule = optional(string),
        pattern  = optional(string),

        # Additional rules, named "<function>-<key>", each with an optional constant JSON input
        schedules = optional(map(object({
          expression  = string,
          input       = optional(string),
          description = optional(string),
          enabled     = optional(bool, true)
        })), {}),
        patterns = optional(map(object({
          pattern     = string,
          input       = optional(string),
          description = optional(string),
          enabled     = optional(bool, true)
        })), {})
      }), {})
    }), {})
  }))

  validation {
    condition     = !contains(keys(var.lambdas), "alb")
    error_message = "'alb' can't be used as a Lambda key: the Lambda's security group would be named like the ALB's."
  }

  validation {
    condition     = length([for k, v in var.lambdas : k if v.alb != null]) == length(distinct([for k, v in var.lambdas : v.alb.priority if v.alb != null]))
    error_message = "alb.priority must be unique across all Lambdas."
  }

  validation {
    condition = alltrue([for k, v in var.lambdas : v.alb == null ? true : (
      length(v.alb.path_patterns) + length(v.alb.host_headers) + length(v.alb.http_request_methods) >= 1 &&
      length(v.alb.path_patterns) + length(v.alb.host_headers) + length(v.alb.http_request_methods) <= 5 &&
      v.alb.priority >= 1 && v.alb.priority <= 50000
    )])
    error_message = "Each alb block needs 1 to 5 condition values in total (path_patterns, host_headers, http_request_methods) and a priority between 1 and 50000."
  }

  validation {
    condition = alltrue(flatten([for k, v in var.lambdas : [
      for rule_key in concat(keys(v.event_triggers.cloudwatch.schedules), keys(v.event_triggers.cloudwatch.patterns)) :
      can(regex("^[A-Za-z0-9_-]+$", rule_key)) && !contains(["schedule", "pattern"], rule_key)
    ]]))
    error_message = "cloudwatch.schedules and cloudwatch.patterns keys may only contain letters, digits, '-' and '_', and must not be 'schedule' or 'pattern' (reserved for the single-rule fields)."
  }

  validation {
    condition = alltrue([for k, v in var.lambdas :
      length(setintersection(keys(v.event_triggers.cloudwatch.schedules), keys(v.event_triggers.cloudwatch.patterns))) == 0
    ])
    error_message = "A key can't be used in both cloudwatch.schedules and cloudwatch.patterns of the same Lambda."
  }

  validation {
    condition = alltrue(flatten([for k, v in var.lambdas : [
      for q, c in v.event_triggers.sqs_queue_configuration : c.maximum_concurrency == null ? true : (c.maximum_concurrency >= 2 && c.maximum_concurrency <= 1000)
    ]]))
    error_message = "sqs_queue_configuration maximum_concurrency must be between 2 and 1000."
  }
}

### Logging
#
variable "grafana_promtail_lambda_arn" {
  description = "ARN of Lambda that will forward on logs to Grafana"
  type        = string
  default     = null
}

variable "log_retention_in_days" {
  description = "Retention for the Lambdas' log groups. null keeps logs forever"
  type        = number
  default     = null
}
