# Resources the example needs that would normally live outside of the application. The
# network isn't one of them: the VPC comes from helper-shared-resources in the
# infrastructure repo, which hands vpc_id and subnet_ids to the workspace

resource "aws_sqs_queue" "jobs" {
  name                       = "${var.application_name}-jobs"
  visibility_timeout_seconds = 60
  sqs_managed_sse_enabled    = true
}
