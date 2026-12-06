output "state_bucket" {
  description = "Name of the S3 bucket holding OpenTofu state."
  value       = aws_s3_bucket.state.id
}

output "backend_config" {
  description = "Contents for infra/platform/backend.hcl."
  value       = <<-EOT
    bucket = "${aws_s3_bucket.state.id}"
    region = "${var.region}"
  EOT
}
