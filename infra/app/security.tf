# Two security groups. Terraform removes AWS's default allow-all egress, so only the rules below exist.
#   alb-sg:  ingress from Cloudflare IP ranges only (added with Cloudflare/TLS); egress only to tasks.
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
