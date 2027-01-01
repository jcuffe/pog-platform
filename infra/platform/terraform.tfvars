# The platform's settings. OpenTofu loads this file by itself, and variables.tf
# describes every setting and its default. This repository is public, so never
# put a password or key here.

account_id = "471159137461" # the workflow reads this line too
domain     = "staypog.com"

acme_email         = "jcuffe@gmail.com"
budget_alert_email = "jcuffe@gmail.com"

# The only two zones this account has in us-west-1, both usable by EKS. Pinned
# so that a change in AWS's offerings can't move the subnets.
availability_zones = ["us-west-1a", "us-west-1c"]
