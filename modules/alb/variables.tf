variable "name" {
  description = "Prefix for resource names. The ALB is named after it (cut to 32 characters), target groups \"<name>-<target key>\", the security group \"<name>-alb\""
  type        = string
}

variable "vpc_id" {
  description = "VPC to create the ALB in"
  type        = string
}

variable "subnet_ids" {
  description = "Subnets for the ALB, in at least two availability zones. Private subnets for an internal ALB, public ones (with an internet gateway route) otherwise"
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) >= 2
    error_message = "An ALB needs subnets in at least two availability zones."
  }
}

variable "certificate_arn" {
  description = "ARN of the certificate for the HTTPS listener, in the ALB's region"
  type        = string
}

variable "configuration" {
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
    condition     = length(var.configuration.allowed_cidrs) > 0
    error_message = "At least one CIDR must be allowed to reach the ALB."
  }
}

variable "access_logs" {
  description = "Access logs. They hold client IPs (personal data). If enabled and no bucket is given, one is created with an expiry of expiration_days"

  type = object({
    enabled         = optional(bool, true),
    bucket          = optional(string),
    prefix          = optional(string),
    expiration_days = optional(number, 90),
    force_destroy   = optional(bool, false)
  })

  default = {}
}

variable "targets" {
  description = <<-EOT
    What the HTTPS listener forwards to, keyed by a short name. Each gets a target
    group and a listener rule; requests matching no rule get a 404.

    target_type "lambda": give lambda.function_name and lambda.arn (the ARN to invoke,
    e.g. an alias ARN) and, if invoking an alias or version, lambda.qualifier. The
    module grants the target group permission to invoke it, and nothing else.

    target_type "ip" / "instance": give port, protocol and target_ids. (Untested so far.)
  EOT

  type = map(object({
    # Listener rule priority (1-50000), unique across all targets
    priority = number,

    # Conditions are ANDed. At least one is required, and AWS allows at most 5
    # values across all of them in a single rule
    path_patterns        = optional(list(string), []),
    host_headers         = optional(list(string), []),
    http_request_methods = optional(list(string), []),

    target_type = optional(string, "lambda"),

    lambda = optional(object({
      function_name = string,
      arn           = string,
      qualifier     = optional(string)
    })),

    # If true, the Lambda receives multiValueHeaders/multiValueQueryStringParameters
    # and MUST respond with multiValueHeaders
    multi_value_headers_enabled = optional(bool, false),

    port       = optional(number),
    protocol   = optional(string, "HTTP"),
    target_ids = optional(list(string), []),

    # Off by default: for Lambda targets, health checks cost invocations
    health_check = optional(object({
      enabled             = optional(bool, false),
      path                = optional(string, "/"),
      matcher             = optional(string, "200"),
      interval            = optional(number, 35),
      timeout             = optional(number, 30),
      healthy_threshold   = optional(number, 5),
      unhealthy_threshold = optional(number, 2)
    }), {})
  }))

  default = {}

  validation {
    condition     = length(var.targets) == length(distinct([for k, v in var.targets : v.priority]))
    error_message = "priority must be unique across all targets."
  }

  validation {
    condition = alltrue([for k, v in var.targets :
      length(v.path_patterns) + length(v.host_headers) + length(v.http_request_methods) >= 1 &&
      length(v.path_patterns) + length(v.host_headers) + length(v.http_request_methods) <= 5 &&
      v.priority >= 1 && v.priority <= 50000
    ])
    error_message = "Each target needs 1 to 5 condition values in total (path_patterns, host_headers, http_request_methods) and a priority between 1 and 50000."
  }

  validation {
    condition = alltrue([for k, v in var.targets :
      contains(["lambda", "ip", "instance"], v.target_type) &&
      (v.target_type == "lambda" ? v.lambda != null : (v.port != null && length(v.target_ids) > 0))
    ])
    error_message = "target_type must be lambda (with a lambda block), or ip/instance (with port and target_ids)."
  }
}

variable "firewall_configuration" {
  description = "Attaches a regional WAF to the ALB if any values are supplied. Passed to helper-firewall; see its documentation for the fields"
  type        = any
  default     = null
}

variable "tags" {
  description = "Tags to apply to all resources"
  type        = map(string)
  default     = {}
}
