# These resources were created through the AWS API before OpenTofu could run.
# The first apply adopts them. Delete this file after that.

import {
  to = aws_s3_bucket.state
  id = local.bucket_name
}

import {
  to = aws_s3_bucket_ownership_controls.state
  id = local.bucket_name
}

import {
  to = aws_s3_bucket_public_access_block.state
  id = local.bucket_name
}

import {
  to = aws_s3_bucket_versioning.state
  id = local.bucket_name
}

import {
  to = aws_s3_bucket_server_side_encryption_configuration.state
  id = local.bucket_name
}

import {
  to = aws_s3_bucket_lifecycle_configuration.state
  id = local.bucket_name
}

import {
  to = aws_s3_bucket_policy.state
  id = local.bucket_name
}

import {
  to = aws_iam_openid_connect_provider.github
  id = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/${local.github_host}"
}

import {
  to = aws_iam_role.github_actions
  id = "${var.name}-github-actions"
}

import {
  to = aws_iam_role_policy_attachment.github_actions
  id = "${var.name}-github-actions/arn:aws:iam::aws:policy/AdministratorAccess"
}
