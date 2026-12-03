# Normally created by the infrastructure repo (shared-resources); here so the
# example is self-contained
resource "aws_sqs_queue" "jobs" {
  name                       = "${var.application_name}-jobs"
  visibility_timeout_seconds = 60
  sqs_managed_sse_enabled    = true
}
