output "state_bucket" {
  description = "Name of the S3 bucket holding OpenTofu state."
  value       = aws_s3_bucket.state.id
}
