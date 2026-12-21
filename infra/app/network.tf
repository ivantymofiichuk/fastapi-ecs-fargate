# Public subnets only, no NAT (SPEC §4.3). Tasks get a public IP from the ECS service to reach ECR,
# CloudWatch Logs and STS; security groups make sure nothing reaches them except the ALB.

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  # The ALB needs two AZs. Keys are AZ names, so reordering never recreates a subnet.
  azs = slice(sort(data.aws_availability_zones.available.names), 0, 2)
  public_subnets = {
    for i, az in local.azs : az => cidrsubnet(var.vpc_cidr, 24 - tonumber(split("/", var.vpc_cidr)[1]), i)
  }
}

#trivy:ignore:AVD-AWS-0178 VPC flow logs cost money per GB and add a log group; demo stack, ALB-only ingress
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = var.project_name }
}

# Take over the default security group and leave it with no rules, so nothing can use it by accident.
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.project_name}-default-unused" }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = var.project_name }
}

resource "aws_subnet" "public" {
  for_each = local.public_subnets

  vpc_id            = aws_vpc.main.id
  availability_zone = each.key
  cidr_block        = each.value
  # Public IPs come from the ECS service (assign_public_ip), not from every launch in the subnet.
  map_public_ip_on_launch = false

  tags = { Name = "${var.project_name}-public-${each.key}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.project_name}-public" }
}

resource "aws_route" "public_internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.main.id
}

resource "aws_route_table_association" "public" {
  for_each = aws_subnet.public

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}
