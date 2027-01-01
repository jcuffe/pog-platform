# The EKS control plane. AWS runs it across several availability zones.

resource "aws_eks_cluster" "this" {
  name     = var.name
  role_arn = aws_iam_role.cluster.arn
  version  = var.kubernetes_version

  # Add-ons are declared below, so EKS doesn't install unmanaged copies.
  bootstrap_self_managed_addons = false

  access_config {
    authentication_mode = "API"
    # Administrators are listed below instead, so access doesn't depend on who
    # happened to create the cluster.
    bootstrap_cluster_creator_admin_permissions = false
  }

  vpc_config {
    subnet_ids = [for s in aws_subnet.public : s.id]

    # Operators and GitHub Actions use the public endpoint, where AWS IAM
    # authenticates every request. Their addresses change, so it isn't limited
    # to certain networks. Nodes use the private endpoint.
    endpoint_public_access  = true
    public_access_cidrs     = ["0.0.0.0/0"]
    endpoint_private_access = true
  }

  # EKS defaults to EXTENDED, which costs $0.60/hour instead of $0.10 once a
  # version leaves standard support. STANDARD upgrades the cluster instead:
  # https://docs.aws.amazon.com/eks/latest/userguide/view-upgrade-policy.html
  upgrade_policy {
    support_type = "STANDARD"
  }

  depends_on = [
    aws_iam_role_policy_attachment.cluster,
    aws_route_table_association.public,
  ]
}

# ---------------------------------------------------------------------------
# Who may use the Kubernetes API. Nobody else can, even with AWS permissions,
# until they have an entry here. (EKS adds one for the nodes itself.)
# ---------------------------------------------------------------------------

locals {
  cluster_admins = merge(
    # Created by infra/bootstrap/foundation.yaml.
    { github-actions = "${local.arn_prefix}:iam::${local.account_id}:role/${var.name}-github-actions" },
    { for user in var.cluster_admin_users : user => "${local.arn_prefix}:iam::${local.account_id}:user/${user}" },
  )
}

resource "aws_eks_access_entry" "admin" {
  for_each = local.cluster_admins

  cluster_name  = aws_eks_cluster.this.name
  principal_arn = each.value
}

resource "aws_eks_access_policy_association" "admin" {
  for_each = local.cluster_admins

  cluster_name  = aws_eks_cluster.this.name
  principal_arn = aws_eks_access_entry.admin[each.key].principal_arn
  policy_arn    = "${local.arn_prefix}:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster"
  }
}

# ---------------------------------------------------------------------------
# Add-ons. Without a version, EKS installs its default for the Kubernetes
# version. It never updates them afterwards; see docs/operations.md "Upgrades".
# ---------------------------------------------------------------------------

# Networking must exist before nodes join, or they never become Ready.
resource "aws_eks_addon" "before_nodes" {
  for_each = {
    # Without enableNetworkPolicy, NetworkPolicies (Flux ships some) are
    # accepted but not enforced.
    vpc-cni    = jsonencode({ enableNetworkPolicy = "true" })
    kube-proxy = null
  }

  cluster_name         = aws_eks_cluster.this.name
  addon_name           = each.key
  addon_version        = lookup(var.addon_versions, each.key, null)
  configuration_values = each.value

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"
}

# These run as ordinary pods, so they need nodes first.
resource "aws_eks_addon" "after_nodes" {
  for_each = toset(["coredns", "metrics-server"])

  cluster_name  = aws_eks_cluster.this.name
  addon_name    = each.key
  addon_version = lookup(var.addon_versions, each.key, null)

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  depends_on = [aws_eks_node_group.on_demand, aws_eks_node_group.spot]
}
