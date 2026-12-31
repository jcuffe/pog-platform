# The platform's settings. OpenTofu loads this file by itself, and variables.tf
# describes every setting and its default.
#
# This repository is public. The contact email is private, so it comes from the
# CONTACT_EMAIL secret in GitHub instead: see docs/deployments.md.

domain = "staypog.com"

# The only two zones this account has in us-west-1, both usable by EKS. Pinned
# so that a change in AWS's offerings can't move the subnets.
availability_zones = ["us-west-1a", "us-west-1c"]
