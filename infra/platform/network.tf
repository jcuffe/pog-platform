# A dedicated VPC with one public subnet per availability zone. There is
# deliberately no NAT gateway: nodes have public IPs for outbound traffic, and
# their security group admits only the load balancer and the cluster itself.

data "aws_availability_zones" "available" {
  state = "available"

  # EKS cannot place its control plane interfaces in these zones, one of which
  # is in us-west-1 (the us-east-1 entry only matters if we move there):
  # https://docs.aws.amazon.com/eks/latest/userguide/network-reqs.html
  exclude_zone_ids = ["use1-az3", "usw1-az2", "cac1-az3"]

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

data "aws_ec2_instance_type_offerings" "node" {
  for_each      = toset(var.instance_types)
  location_type = "availability-zone"

  filter {
    name   = "instance-type"
    values = [each.value]
  }
}

locals {
  # Zones that EKS supports and that offer every instance type we may launch.
  candidate_zones = sort(setintersection(
    data.aws_availability_zones.available.names,
    [for o in data.aws_ec2_instance_type_offerings.node : o.locations]...
  ))

  availability_zones = coalesce(
    var.availability_zones,
    slice(local.candidate_zones, 0, min(3, length(local.candidate_zones))),
  )
}

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = var.name }

  lifecycle {
    precondition {
      condition     = length(local.availability_zones) >= 2
      error_message = "EKS needs two availability zones, but this account has only ${length(local.availability_zones)} usable in ${var.region}."
    }
  }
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
  for_each = { for i, az in local.availability_zones : az => i }

  vpc_id            = aws_vpc.this.id
  availability_zone = each.key
  # Pods get VPC addresses, so subnets are /20 (4,091 usable) rather than /24.
  cidr_block = cidrsubnet(var.vpc_cidr, 4, each.value)
  # Managed nodes in public subnets can't join the cluster without this:
  # https://docs.aws.amazon.com/eks/latest/userguide/managed-node-groups.html
  map_public_ip_on_launch = true

  tags = { Name = "${var.name}-public-${each.key}" }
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
  for_each = aws_subnet.public

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}
