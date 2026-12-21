#trivy:ignore:AVD-AWS-0053 internet-facing by design; alb-sg only admits Cloudflare IP ranges (none until the TLS PR)
resource "aws_lb" "app" {
  name               = var.project_name
  load_balancer_type = "application"
  internal           = false
  security_groups    = [aws_security_group.alb.id]
  subnets            = [for s in aws_subnet.public : s.id]

  drop_invalid_header_fields = true
  enable_deletion_protection = false # `make destroy` must work (SPEC §4.3)
  # Access logs off for cost (SPEC §4.3).
}

resource "aws_lb_target_group" "app" {
  name                 = var.project_name
  port                 = local.container_port
  protocol             = "HTTP"
  target_type          = "ip"
  vpc_id               = aws_vpc.main.id
  deregistration_delay = 30 # default 300s makes every deploy and destroy wait 5 minutes

  health_check {
    path                = "/health"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

# Temporary: plain HTTP forward until the Cloudflare/TLS PR adds HTTPS and turns this into a redirect.
# Nothing can reach it meanwhile: alb-sg has no ingress rules yet.
#trivy:ignore:AVD-AWS-0054 temporary HTTP forward; alb-sg has no ingress until the TLS PR, which makes this a 301 to HTTPS
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}
