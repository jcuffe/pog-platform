# The node is disposable; this volume is not. It holds everything that makes
# the cluster *this* cluster: k3s state (sqlite datastore, CA and certs,
# node identity), container image cache and local-path PersistentVolumes.
# A replacement node (after a Spot interruption, an instance refresh or a
# k3s upgrade) re-attaches it and the cluster carries on where it left off.

resource "aws_ebs_volume" "data" {
  availability_zone = local.availability_zone
  size              = var.data_volume_size
  type              = "gp3"
  encrypted         = true

  tags = {
    Name                    = "${var.name}-data"
    "${var.name}:snapshots" = "daily"
  }

  lifecycle {
    # Cluster state and app data live here. To really delete it, remove this
    # guard deliberately first.
    prevent_destroy = true
  }
}

resource "aws_dlm_lifecycle_policy" "data" {
  description        = "${var.name} daily snapshots of the k3s data volume"
  execution_role_arn = aws_iam_role.dlm.arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]
    target_tags = {
      "${var.name}:snapshots" = "daily"
    }

    schedule {
      name      = "daily"
      copy_tags = true

      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = ["05:00"]
      }

      retain_rule {
        count = var.data_volume_snapshot_retention
      }

      tags_to_add = {
        SnapshotCreator = "dlm"
      }
    }
  }
}
