# These reousrces are created outside of this repo (by the helper-shared-resources), which uses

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

resource "aws_sqs_queue" "jobs" {
  name                       = "${var.application_name}-jobs"
  visibility_timeout_seconds = 60
  sqs_managed_sse_enabled    = true
}
