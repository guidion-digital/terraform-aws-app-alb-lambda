Part of the [Terrappy framework](https://github.com/guidion-digital/terrappy).

---

# ALB + Lambda Application Module

Application module that deploys Lambdas behind an Application Load Balancer. Internal by default, so an application can be reached from private networks (such as a VPN) without being exposed to the internet. It can also deploy a public ALB. It is the private-network counterpart of [app-apigw-lambda](https://github.com/guidion-digital/terraform-aws-app-apigw-lambda) and follows its conventions: the same `lambdas{}` / `common_lambda_configuration` shape, the same `event_triggers` fields, Lambdas created with `helper-lambda`, certificates with `helper-acm-validation`, WAF with `helper-firewall`, and log forwarding to Grafana.

```
Private network -> Transit Gateway -> VPC -> ALB (HTTPS, allowed CIDRs only)
                                           -> listener rule -> Lambda alias
SQS queue          -> event source mapping -> Lambda alias
EventBridge rule   -> target + permission  -> Lambda alias
```

## What it creates

- An ALB (`internal = true` by default) in the given subnets, with a security group that only admits `alb_configuration.allowed_cidrs` on 443 (and 80, which redirects to 443).
- An HTTPS listener whose default action is a fixed 404. Each Lambda with an `alb` block gets a target group, a listener rule (path, host and/or method conditions) and a Lambda permission limited to that target group.
- One Lambda per `lambdas{}` key, named `<application_name>-<key>`, with a `live` alias. The ALB, SQS and EventBridge all invoke the alias.
- SQS event source mappings and EventBridge rules (schedules and patterns), each permission scoped to the rule's ARN.
- A certificate covering the main domain and `subdomains`, validated in the DNS account, and A alias records there pointing at the ALB.
- ALB access logs, to a bucket you give or one the module creates (expires after 90 days by default; the logs hold client IPs).
- Optionally, a regional WAF on the ALB, and Grafana promtail subscriptions on the Lambdas' log groups.

## What it does not create

- The VPC, subnets and Transit Gateway attachment. Use `helper-shared-resources` in the infrastructure repo, and make sure the networks that should reach the ALB are routed to the VPC.
- SQS queues, databases, secrets and other supporting resources. They come from the infrastructure repo; this module only attaches Lambdas to queues.
- IAM roles. Each Lambda's `role_arn` comes from Cinfra, as with app-apigw-lambda. A role used with SQS needs `sqs:ReceiveMessage`, `sqs:DeleteMessage` and `sqs:GetQueueAttributes` on its queues.

## Who can invoke the Lambdas

A Lambda's resource policy only allows the sources configured for it: the ALB target group for an `alb` block, and each EventBridge rule for `cloudwatch` triggers. SQS mappings are polled by the Lambda service with the function's own role, so they need no resource policy statement. No function URLs are created. IAM principals in the account that have `lambda:InvokeFunction` can still call a function directly; restricting those is a matter for IAM, not this module.

## Network policy

`alb_configuration.allowed_cidrs` decides which ranges can reach the listeners, and defaults to `0.0.0.0/0`. For an internal ALB that admits any network routed to the VPC; for a public ALB, the whole internet. To narrow it, give the source ranges of the networks that should reach the ALB as the VPC sees them (after any NAT, e.g. a Client VPN source-NATs clients to its ENI addresses). The ranges to use are deliberately not kept in this repository; ask Cloud Infra.

The DNS records are public, but for an internal ALB they resolve to private addresses, so they only work from networks routed to the VPC.

### Public ALBs

Set `alb_configuration.internal = false`, give public subnets (with a route to an internet gateway) as `alb_subnet_ids`, and leave `allowed_cidrs` at its default (`0.0.0.0/0`) or set an allowlist. Consider enabling `firewall_configuration` for a public ALB. Only IPv4 is supported.

## Usage

```hcl
provider "aws" {
  region = "eu-central-1"
}

# Must be in the ALB's region: the certificate it creates is attached to the listener.
# (Unlike app-apigw-lambda, where it must be us-east-1.)
provider "aws" {
  alias  = "requester"
  region = "eu-central-1"
}

provider "aws" {
  alias  = "dns_account"
  region = "us-east-1"

  assume_role {
    role_arn = var.domain_account_role
  }
}

module "my_app" {
  source  = "app.terraform.io/guidion/app-alb-lambda/aws"
  version = "~> 0.1"

  providers = {
    aws.dns_account_external = aws.dns_account
    aws.requester_external   = aws.requester
  }

  application_name = var.application_name
  stage            = var.stage
  project          = var.project
  parent_zone      = var.parent_zone

  vpc_config = {
    vpc_id         = var.vpc_id
    alb_subnet_ids = var.private_subnet_ids
  }

  alb_configuration = {
    allowed_cidrs = var.allowed_cidrs
  }

  common_lambda_configuration = {
    runtime = "nodejs22.x"
    timeout = 30
  }

  lambdas = {
    "api" = {
      source_dir  = "${path.module}/dist/api"
      handler     = "index.restHandler"
      role_arn    = var.lambda_role_arns["api"]
      vpc_enabled = true

      alb = {
        priority                    = 100
        path_patterns               = ["/*"]
        multi_value_headers_enabled = true # handler must return multiValueHeaders
      }
    }

    "jobs" = {
      source_dir  = "${path.module}/dist/jobs"
      handler     = "index.jobsHandler"
      role_arn    = var.lambda_role_arns["jobs"]
      vpc_enabled = true

      event_triggers = {
        sqs_queues = ["${var.application_name}-sync"]
        sqs_queue_configuration = {
          "${var.application_name}-sync" = { batch_size = 1, maximum_concurrency = 2 }
        }

        cloudwatch = {
          schedule = "cron(0 4 * * ? *)"
          schedules = {
            "notify" = { expression = "rate(5 minutes)", input = jsonencode({ task = "notify" }) }
          }
        }
      }
    }
  }
}
```

See [examples/test_app](examples/test_app) for a complete, deployable example.

## Inputs

| Name                          | Description                                                                                                                                                                      |
| ----------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `application_name`            | Prefix for all resource names. The ALB and target group names are cut to 32 characters                                                                                           |
| `stage`, `project`            | Tagging                                                                                                                                                                          |
| `parent_zone`                 | Public zone (in the DNS account) for the records                                                                                                                                 |
| `main_subdomain`              | Main certificate domain under `parent_zone`. Defaults to `application_name`                                                                                                      |
| `subdomains`                  | Extra subdomains of `parent_zone`, added to the certificate and pointed at the ALB                                                                                               |
| `parent_zone_in_domains`      | Use `parent_zone` itself as the main domain. Default `false`                                                                                                                     |
| `acm_certificate_arn`         | Use an existing certificate (in the ALB's region) instead of creating one                                                                                                        |
| `vpc_config`                  | `vpc_id`, `alb_subnet_ids` (at least two AZs), and optionally `lambda_subnet_ids` (default: `alb_subnet_ids`) for Lambdas with `vpc_enabled = true`                              |
| `alb_configuration`           | `allowed_cidrs` (`0.0.0.0/0`), `internal` (true), `http_redirect` (true), `ssl_policy` (TLS 1.3/1.2), `idle_timeout`, `deletion_protection`, `drop_invalid_header_fields` (true) |
| `access_logs`                 | `enabled` (true), `bucket` (existing; created if null), `prefix`, `expiration_days` (90), `force_destroy`                                                                        |
| `firewall_configuration`      | Enables a regional WAF on the ALB. Same shape as app-apigw-lambda. Default `null` (off)                                                                                          |
| `common_lambda_configuration` | Defaults for all Lambdas. Values on a Lambda win; `environment` is merged with the Lambda's values winning                                                                       |
| `lambdas`                     | See below                                                                                                                                                                        |
| `grafana_promtail_lambda_arn` | Forward the Lambdas' logs to Grafana                                                                                                                                             |
| `log_retention_in_days`       | Retention for the Lambdas' log groups. Default `null` (forever)                                                                                                                  |

### `lambdas{}`

The Lambda fields (`source_dir`, `handler`, `runtime`, `role_arn`, `memory_size`, `timeout`, `reserved_concurrent_executions`, `environment`, `vpc_enabled`, `vpc_config`, `security_group_rules`, `publish_version`, `latest_version_alias`) are as in app-apigw-lambda. Two blocks are specific to this module or extended by it.

`alb` puts the Lambda behind the ALB:

| Field                         | Description                                                                                                      |
| ----------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| `priority`                    | Listener rule priority, 1 to 50000, unique across the Lambdas. Lower is evaluated first                          |
| `path_patterns`               | e.g. `["/api/*"]`                                                                                                |
| `host_headers`                | e.g. `["app.example.com"]`                                                                                       |
| `http_request_methods`        | e.g. `["GET", "POST"]`                                                                                           |
| `multi_value_headers_enabled` | Default `false`. If `true`, the handler must respond with `multiValueHeaders` (needed for several `Set-Cookie`s) |
| `health_check`                | Off by default, since health checks invoke the Lambda                                                            |

Conditions are ANDed, and AWS allows 1 to 5 values in total across them. A response through the ALB is limited to 1 MB, which matters if the frontend is bundled into the Lambda.

`event_triggers` keeps app-apigw-lambda's `sqs_queues` and `cloudwatch` fields, so those can be copied unchanged, and adds the rest. DynamoDB stream triggers (`dynamodb_tables`) are not supported: Terraform silently drops the field if it is passed, so no trigger would be created.

| Field                                | Description                                                                                                                                           |
| ------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------- |
| `sqs_queues`                         | Queue names (this account and region) or ARNs                                                                                                         |
| `sqs_queue_configuration`            | Per queue: `batch_size` (1), `maximum_batching_window_in_seconds`, `maximum_concurrency` (2 to 1000), `report_batch_item_failures` (false), `enabled` |
| `cloudwatch.schedule`                | One `rate()` or `cron()` rule, named `<function>-schedule`                                                                                            |
| `cloudwatch.pattern`                 | One event pattern rule, named `<function>-pattern`                                                                                                    |
| `cloudwatch.schedules` / `.patterns` | More rules, keyed by name (`<function>-<key>`), each with an optional constant JSON `input`                                                           |

Queue names must be known at plan time, as they key the event source mappings. Schedules use EventBridge rules (UTC), not EventBridge Scheduler, so no IAM role is needed.

The trigger logic lives in [modules/event_triggers](modules/event_triggers) and is written to be moved into a standalone `helper-lambda-triggers` module.

## Submodules

Two parts are written as self-contained modules, taking only plain inputs, so they can later be published as helpers:

| Submodule                                        | Future helper            | Does                                                                                                                                                                                                                                                                                                                            |
| ------------------------------------------------ | ------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [modules/alb](modules/alb)                       | `helper-alb`             | The ALB, its security group, the HTTPS listener (404 default) and HTTP redirect, access-logs bucket, optional WAF, and a target group plus listener rule per entry in `targets`. For Lambda targets it also grants that target group invoke permission. `ip` and `instance` targets are supported by the interface but untested |
| [modules/event_triggers](modules/event_triggers) | `helper-lambda-triggers` | SQS event source mappings and EventBridge rules for one Lambda, each rule with its own permission                                                                                                                                                                                                                               |

This module adds what's specific to Lambdas behind a Guidion domain: the Lambdas themselves (helper-lambda), the certificate (helper-acm-validation), the DNS records, and the mapping from `lambdas{}` to the submodules' inputs.

## Outputs

`alb_arn`, `alb_dns_name`, `alb_zone_id`, `alb_security_group_id`, `https_listener_arn`, `certificate_arn`, `domains`, `urls`, `target_group_arns`, `lambdas` (all helper-lambda outputs), `lambda_arns`, `lambda_function_names`, `event_triggers`, `access_logs_bucket`, `firewall`.

## Differences from app-apigw-lambda

- `aws.requester_external` must be in the ALB's region, not `us-east-1`. The module checks this.
- No API Gateway, OpenAPI, authorisers, API keys or throttling; routing is by listener rules. Authentication is up to the application.
- No VPC, secrets, SSM, DynamoDB, SQS or ElastiCache creation. These belong in the infrastructure repo.
- Triggers invoke the `live` alias rather than `$LATEST`, and each EventBridge rule has its own permission.
- In `environment`, the Lambda's values win over `common_lambda_configuration` (in app-apigw-lambda the common ones do).

## Testing

`examples/test_app` is applied by CI in a Terraform Cloud workspace. Locally, the module applies against Ministack (`tfmini`), though Ministack reports some drift on a second plan (the redirect listener, the Lambda security group's egress rule and the target group's protocol) that real AWS doesn't. On real AWS (2026-11-20) the following were verified: HTTPS over the VPN to an internal ALB with no egress rules, host and path routing, the fixed 404, the HTTP redirect, SQS and schedule triggers invoking the published version through the alias (also after a new version was published), each Lambda's resource policy holding only its own sources, the WAF attaching, and an empty second plan.
