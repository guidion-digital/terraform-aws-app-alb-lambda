terraform {
  # Cross-object references in variable validations need >= 1.9
  required_version = ">= 1.9.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0.0, < 7.0.0"
      configuration_aliases = [
        # Must be in the same region as the ALB (the default provider), since
        # the certificate is created with it and attached to the listener
        aws.requester_external,
        # The account holding var.parent_zone. Region is irrelevant (Route53 is global)
        aws.dns_account_external
      ]
    }
  }
}
