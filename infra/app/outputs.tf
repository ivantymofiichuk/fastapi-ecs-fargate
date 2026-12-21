output "vpc_id" {
  description = "VPC ID."
  value       = aws_vpc.main.id
}

output "public_subnet_ids" {
  description = "Public subnet IDs, keyed by AZ."
  value       = { for az, s in aws_subnet.public : az => s.id }
}

output "alb_security_group_id" {
  description = "Security group for the ALB."
  value       = aws_security_group.alb.id
}

output "task_security_group_id" {
  description = "Security group for the ECS tasks."
  value       = aws_security_group.task.id
}

output "ecr_repository_url" {
  description = "Push images here, tagged with the git SHA (`make push IMAGE_TAG=<sha>`)."
  value       = aws_ecr_repository.app.repository_url
}

output "alb_dns_name" {
  description = "ALB DNS name. Unreachable directly by design: only Cloudflare ranges get in."
  value       = aws_lb.app.dns_name
}

output "ecs_cluster_name" {
  description = "ECS cluster name."
  value       = aws_ecs_cluster.main.name
}

output "ecs_service_name" {
  description = "ECS service name."
  value       = aws_ecs_service.app.name
}

output "target_group_arn" {
  description = "Target group ARN, for checking health: aws elbv2 describe-target-health --target-group-arn <arn>."
  value       = aws_lb_target_group.app.arn
}

output "app_url" {
  description = "Public URL (through Cloudflare). curl <app_url>/health"
  value       = "https://${var.domain_name}"
}
