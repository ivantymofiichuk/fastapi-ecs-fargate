# DNS and TLS (SPEC §4.3). The domain is on Cloudflare; there is no Route 53.
# Cloudflare's SSL mode must be Full (strict). It's a zone-wide setting the owner sets once in the
# dashboard (SSL/TLS -> Overview); Terraform deliberately doesn't manage it.

resource "aws_acm_certificate" "app" {
  domain_name       = var.domain_name
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

# Validation records must be DNS-only (not proxied) so ACM sees the CNAME itself.
resource "cloudflare_dns_record" "acm_validation" {
  for_each = {
    for dvo in aws_acm_certificate.app.domain_validation_options : dvo.domain_name => {
      name    = trimsuffix(dvo.resource_record_name, ".")
      type    = dvo.resource_record_type
      content = trimsuffix(dvo.resource_record_value, ".")
    }
  }

  zone_id = var.cloudflare_zone_id
  name    = each.value.name
  type    = each.value.type
  content = each.value.content
  ttl     = 60
  proxied = false
  comment = "ACM validation for ${var.project_name} (Terraform)"
}

resource "aws_acm_certificate_validation" "app" {
  certificate_arn         = aws_acm_certificate.app.arn
  validation_record_fqdns = [for r in cloudflare_dns_record.acm_validation : r.name]
}

# Proxied through Cloudflare: visitors only ever see Cloudflare's edge, and alb-sg only admits
# Cloudflare's IP ranges. TTL must be 1 (automatic) for proxied records.
resource "cloudflare_dns_record" "app" {
  zone_id = var.cloudflare_zone_id
  name    = var.domain_name
  type    = "CNAME"
  content = aws_lb.app.dns_name
  ttl     = 1
  proxied = true
  comment = "${var.project_name} ALB (Terraform)"
}
