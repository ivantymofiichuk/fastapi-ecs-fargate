#trivy:ignore:AVD-AWS-0053 internet-facing by design; alb-sg only admits Cloudflare IP ranges and HTTPS only forwards our hostname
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

# Port 80 only redirects to HTTPS.
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"
    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }

  # Switch 80 to a redirect only after the HTTPS rule forwards to the target group, so the running
  # service's target group is never left without a listener.
  depends_on = [aws_lb_listener_rule.app]
}

# HTTPS with the ACM cert. Cloudflare connects here in Full (strict) mode and checks the cert.
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.app.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate_validation.app.certificate_arn

  # Cloudflare's IP ranges are shared by every Cloudflare customer, so anyone could proxy their own
  # hostname to this ALB. Only our hostname is forwarded; everything else gets a 404.
  default_action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      message_body = "Not found"
      status_code  = "404"
    }
  }
}

resource "aws_lb_listener_rule" "app" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 10

  condition {
    host_header {
      values = [var.domain_name]
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}
