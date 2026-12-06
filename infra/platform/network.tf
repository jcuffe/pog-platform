# A dedicated VPC with a single public subnet. There is deliberately no NAT
# gateway (about $32/month) and there are no VPC endpoints (about $7/month
# each): the node has a public IP and reaches AWS APIs over the internet.

locals {
  availability_zone = coalesce(var.availability_zone, "${var.region}a")
}

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = var.name }
}

# Strip all rules from the VPC's default security group so nothing can
# accidentally use it.
resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id

  tags = { Name = "${var.name}-default-unused" }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id

  tags = { Name = var.name }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.this.id
  availability_zone       = local.availability_zone
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, 0)
  map_public_ip_on_launch = true # Needed for outbound access until the Elastic IP is attached.

  tags = { Name = "${var.name}-public-${local.availability_zone}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }

  tags = { Name = "${var.name}-public" }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# Only HTTP(S) is open to the world. There is no SSH (22) and no Kubernetes
# API (6443): operators reach both through SSM Session Manager.
resource "aws_security_group" "node" {
  name        = "${var.name}-node"
  description = "k3s node: public HTTP/HTTPS ingress only"
  vpc_id      = aws_vpc.this.id

  tags = { Name = "${var.name}-node" }
}

resource "aws_vpc_security_group_ingress_rule" "node_http" {
  for_each = toset(["80", "443"])

  security_group_id = aws_security_group.node.id
  description       = "Public ingress (Traefik) on ${each.value}"
  ip_protocol       = "tcp"
  from_port         = tonumber(each.value)
  to_port           = tonumber(each.value)
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "node_all" {
  security_group_id = aws_security_group.node.id
  description       = "All outbound (package installs, image pulls, AWS APIs, ACME)"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}
