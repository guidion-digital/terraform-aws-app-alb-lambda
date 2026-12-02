# In order to have invocations of this module re-usable across different instances,
# it is important that the following are variables.
#
# Their values are to come from elsewhere:
# - TFC workspaces get their values from TFC, whilst S3 (pseudo-TFC) workspaces
# - get theirs from a tfvars file in the configured S3 location for their backend
variable "application_name" {}
variable "domain_account_role" {}
variable "parent_zone" {}
variable "project" {}
variable "role_arn" {}
variable "stage" {}

# The example builds its own network (see module.vpc below). In real use it comes
# from helper-shared-resources in the infrastructure repo
variable "vpc_cidr" {}

# Networks allowed to reach the ALB (see INFORMATION_FOR_DEPLOY.md, not in git)
variable "allowed_cidrs" { type = list(string) }

variable "region" { default = "eu-central-1" }

provider "aws" {
  region = var.region
}

# Must be in the ALB's region: the certificate it creates is attached to the listener
provider "aws" {
  alias  = "requester"
  region = var.region
}

# Holds var.parent_zone. Route53 is global, so the region doesn't matter
provider "aws" {
  alias  = "dns_account"
  region = "us-east-1"

  assume_role {
    role_arn = var.domain_account_role
  }
}

# Normally created by the infrastructure repo (helper-shared-resources, which uses
# this same module); here so the example is self-contained. Private subnets only:
# an internal ALB needs no internet gateway, and Lambda invokes ALB targets through
# the Lambda service, not over the VPC network
module "vpc" {
  source  = "aws-ia/vpc/aws"
  version = "4.4.4"

  name       = var.application_name
  cidr_block = var.vpc_cidr
  az_count   = 2

  subnets = {
    private = {
      netmask = 26
    }
  }
}

# Normally created by the infrastructure repo (shared-resources); here so the
# example is self-contained
resource "aws_sqs_queue" "jobs" {
  name                       = "${var.application_name}-jobs"
  visibility_timeout_seconds = 60
  sqs_managed_sse_enabled    = true
}

module "alb_app_x" {
  source = "../../"

  providers = {
    aws.dns_account_external = aws.dns_account
    aws.requester_external   = aws.requester
  }

  application_name = var.application_name
  stage            = var.stage
  project          = var.project
  parent_zone      = var.parent_zone
  subdomains       = ["alt"]

  vpc_config = {
    vpc_id         = module.vpc.vpc_attributes.id
    alb_subnet_ids = [for _, subnet in module.vpc.private_subnet_attributes_by_az : subnet.id]
  }

  alb_configuration = {
    allowed_cidrs = var.allowed_cidrs
  }

  access_logs = {
    force_destroy   = true
    expiration_days = 7
  }

  common_lambda_configuration = {
    runtime     = "python3.12"
    memory_size = 128
    timeout     = 10
    environment = {
      STAGE = var.stage
    }
  }

  lambdas = {
    # Serves everything under /api via the ALB. Nothing else can invoke it
    "web" = {
      source_dir  = "${path.module}/dist/web"
      handler     = "web.handler"
      role_arn    = var.role_arn
      vpc_enabled = true

      alb = {
        priority      = 10
        path_patterns = ["/api", "/api/*"]
      }
    }

    # No ALB: only the queue and the rules below can invoke it
    "worker" = {
      source_dir = "${path.module}/dist/worker"
      handler    = "worker.handler"
      role_arn   = var.role_arn

      event_triggers = {
        # app-apigw-lambda style: a queue name, and a single schedule
        sqs_queues = [aws_sqs_queue.jobs.name]
        sqs_queue_configuration = {
          (aws_sqs_queue.jobs.name) = {
            batch_size                 = 5
            maximum_concurrency        = 2
            report_batch_item_failures = true
          }
        }

        cloudwatch = {
          schedule = "rate(1 hour)"

          # Additional schedules, each with its own input
          schedules = {
            "nightly" = {
              expression = "cron(0 4 * * ? *)"
              input      = jsonencode({ task = "nightly" })
            }
            "digest" = {
              expression = "rate(6 hours)"
              input      = jsonencode({ task = "digest" })
            }
          }
        }
      }
    }
  }
}

output "urls" {
  value = module.alb_app_x.urls
}

output "lambda_function_names" {
  value = module.alb_app_x.lambda_function_names
}
