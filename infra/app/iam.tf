# ECS roles. Both live under the app IAM path with the bootstrap permissions boundary (SPEC §4.3).

data "aws_iam_policy_document" "ecs_tasks_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }

    # Confused-deputy guard: only ECS acting for this account may assume the roles.
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

# Execution role: used by the ECS agent to pull the image and write logs.
resource "aws_iam_role" "task_execution" {
  name                 = "${var.project_name}-task-execution"
  path                 = local.app_iam_path
  permissions_boundary = local.app_permissions_boundary_arn
  assume_role_policy   = data.aws_iam_policy_document.ecs_tasks_trust.json
}

# The boundary caps this AWS-managed policy (ECR pull and logs on "*") to the project repo and log group.
resource "aws_iam_role_policy_attachment" "task_execution" {
  role       = aws_iam_role.task_execution.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# Task role: what the app itself may call. The app calls no AWS APIs, so it has no policies.
resource "aws_iam_role" "task" {
  name                 = "${var.project_name}-task"
  path                 = local.app_iam_path
  permissions_boundary = local.app_permissions_boundary_arn
  assume_role_policy   = data.aws_iam_policy_document.ecs_tasks_trust.json
}
