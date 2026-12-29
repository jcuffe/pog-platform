# Lets GitHub Actions act in this account with short-lived credentials and no
# stored key. Only jobs in this repository's `production` environment qualify,
# and that environment requires approval.

locals {
  github_host = "token.actions.githubusercontent.com"
}

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://${local.github_host}"
  client_id_list = ["sts.amazonaws.com"]

  lifecycle {
    # AWS fills this in by itself.
    ignore_changes = [thumbprint_list]
  }
}

resource "aws_iam_role" "github_actions" {
  name        = "${var.name}-github-actions"
  description = "OpenTofu runs from GitHub Actions, approved in the production environment"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.github_host}:aud" = "sts.amazonaws.com"
          "${local.github_host}:sub" = "repo:${var.github_repository}:environment:production"
        }
      }
    }]
  })

  lifecycle {
    prevent_destroy = true
  }
}

# The platform stack creates networks, clusters and IAM roles, so anything much
# narrower could grant itself the rest.
resource "aws_iam_role_policy_attachment" "github_actions" {
  role       = aws_iam_role.github_actions.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}
