# The public entry point: a Network Load Balancer that passes TCP 80/443 to
# Traefik's NodePorts on every node. OpenTofu owns it, so the cluster needs no
# load balancer controller and no AWS credentials.

locals {
  # Must match the nodePorts in infrastructure/controllers/traefik.yaml.
  ingress_ports = {
    http  = { listener = 80, node = 30080 }
    https = { listener = 443, node = 30443 }
  }
}

resource "aws_security_group" "load_balancer" {
  name        = "${var.name}-load-balancer"
  description = "Public HTTP/HTTPS to the ingress load balancer"
  vpc_id      = aws_vpc.this.id

  tags = { Name = "${var.name}-load-balancer" }
}

resource "aws_vpc_security_group_ingress_rule" "load_balancer" {
  for_each = local.ingress_ports

  security_group_id = aws_security_group.load_balancer.id
  description       = "Public ${each.key}"
  ip_protocol       = "tcp"
  from_port         = each.value.listener
  to_port           = each.value.listener
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "load_balancer" {
  for_each = local.ingress_ports

  security_group_id = aws_security_group.load_balancer.id
  description       = "Traefik NodePort (${each.key})"
  ip_protocol       = "tcp"
  from_port         = each.value.node
  to_port           = each.value.node
  cidr_ipv4         = var.vpc_cidr
}

# The only inbound path to the nodes from outside the cluster.
resource "aws_vpc_security_group_ingress_rule" "nodes_from_load_balancer" {
  for_each = local.ingress_ports

  security_group_id            = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
  description                  = "Load balancer to Traefik (${each.key})"
  ip_protocol                  = "tcp"
  from_port                    = each.value.node
  to_port                      = each.value.node
  referenced_security_group_id = aws_security_group.load_balancer.id
}

resource "aws_lb" "ingress" {
  name               = "${var.name}-ingress"
  load_balancer_type = "network"
  internal           = false
  subnets            = [for s in aws_subnet.public : s.id]
  security_groups    = [aws_security_group.load_balancer.id]

  # A zone can have a single node. While that node is being replaced, its zone
  # would otherwise have nowhere to send traffic.
  enable_cross_zone_load_balancing = true

  depends_on = [aws_internet_gateway.this]
}

resource "aws_lb_target_group" "ingress" {
  for_each = local.ingress_ports

  name        = "${var.name}-ingress-${each.key}"
  vpc_id      = aws_vpc.this.id
  protocol    = "TCP"
  port        = each.value.node
  target_type = "instance"

  # With client IP preservation on, a node can't reach itself through the load
  # balancer, which breaks cert-manager's self-check:
  # https://docs.aws.amazon.com/elasticloadbalancing/latest/network/load-balancer-troubleshooting.html
  # The proxy protocol carries the real client address to Traefik instead.
  preserve_client_ip = false
  proxy_protocol_v2  = true

  deregistration_delay = 60

  health_check {
    protocol            = "TCP"
    interval            = 10
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
}

resource "aws_lb_listener" "ingress" {
  for_each = local.ingress_ports

  load_balancer_arn = aws_lb.ingress.arn
  protocol          = "TCP"
  port              = each.value.listener

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.ingress[each.key].arn
  }
}

# Registers every current and future node with the load balancer.
resource "aws_autoscaling_attachment" "ingress" {
  for_each = {
    for pair in setproduct(keys(local.node_groups), keys(local.ingress_ports)) :
    "${pair[0]}-${pair[1]}" => { group = pair[0], port = pair[1] }
  }

  autoscaling_group_name = local.node_groups[each.value.group].resources[0].autoscaling_groups[0].name
  lb_target_group_arn    = aws_lb_target_group.ingress[each.value.port].arn
}
