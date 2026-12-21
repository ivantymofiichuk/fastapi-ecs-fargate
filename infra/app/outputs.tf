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
