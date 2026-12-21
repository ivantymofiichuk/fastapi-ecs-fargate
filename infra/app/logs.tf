#trivy:ignore:AVD-AWS-0017 CloudWatch's default encryption is enough for health-check logs; a CMK adds $1/mo and key policy upkeep
resource "aws_cloudwatch_log_group" "app" {
  name              = local.log_group_name
  retention_in_days = 7
}
