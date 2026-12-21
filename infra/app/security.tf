# Two security groups. Terraform removes AWS's default allow-all egress, so only the rules below exist.
#   alb-sg:  ingress 80/443 from Cloudflare IPv4 ranges only; egress only to tasks.
#   task-sg: ingress 8000 only from alb-sg; egress 443 for AWS APIs (no NAT, no VPC endpoints).

resource "aws_security_group" "alb" {
  name        = "${var.project_name}-alb"
  description = "ALB: ingress from Cloudflare only, egress to ECS tasks on 8000"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.project_name}-alb" }
}

resource "aws_security_group" "task" {
  name        = "${var.project_name}-task"
  description = "ECS tasks: ingress 8000 from the ALB only, egress 443 to AWS APIs"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.project_name}-task" }
}

resource "aws_vpc_security_group_egress_rule" "alb_to_task" {
  security_group_id            = aws_security_group.alb.id
  description                  = "To ECS tasks on the app port"
  ip_protocol                  = "tcp"
  from_port                    = 8000
  to_port                      = 8000
  referenced_security_group_id = aws_security_group.task.id
}

resource "aws_vpc_security_group_ingress_rule" "task_from_alb" {
  security_group_id            = aws_security_group.task.id
  description                  = "App port from the ALB only"
  ip_protocol                  = "tcp"
  from_port                    = 8000
  to_port                      = 8000
  referenced_security_group_id = aws_security_group.alb.id
}

#trivy:ignore:AVD-AWS-0104 no NAT or VPC endpoints (SPEC §4.3): tasks reach ECR, Logs and STS over public HTTPS
resource "aws_vpc_security_group_egress_rule" "task_https" {
  security_group_id = aws_security_group.task.id
  description       = "HTTPS to AWS APIs (ECR, CloudWatch Logs, STS)"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

# Cloudflare publishes its edge ranges; only those may reach the ALB. The ALB is IPv4-only, so
# IPv6 ranges aren't needed. Keys are "port/cidr", so a range change only touches that rule.
data "cloudflare_ip_ranges" "edge" {}

resource "aws_vpc_security_group_ingress_rule" "alb_from_cloudflare" {
  for_each = {
    for pair in setproduct([80, 443], data.cloudflare_ip_ranges.edge.ipv4_cidrs) :
    "${pair[0]}/${pair[1]}" => { port = pair[0], cidr = pair[1] }
  }

  security_group_id = aws_security_group.alb.id
  description       = "Cloudflare edge on ${each.value.port}"
  ip_protocol       = "tcp"
  from_port         = each.value.port
  to_port           = each.value.port
  cidr_ipv4         = each.value.cidr
}
