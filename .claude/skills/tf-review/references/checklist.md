# tf-review checklist

Project rules come from SPEC.md and CLAUDE.md; if those change, they win over this list.

## Contents
1. Repo hygiene
2. IAM
3. Network and exposure
4. Encryption and secrets
5. Cloudflare and TLS
6. ECS, ECR, ALB
7. Teardown (`make destroy` must keep working)
8. Cost
9. Plan safety

## 1. Repo hygiene
- No account IDs, emails, domains, zone IDs or tokens in code or `*.tfvars.example`. Account IDs come
  from `data.aws_caller_identity`; domain and zone ID come from gitignored `terraform.tfvars`.
- No real `terraform.tfvars`, `backend.hcl` or state tracked. Backend is partial (`backend "s3" {}`
  plus `backend.hcl` from the bootstrap output), with `use_lockfile = true`.
- Provider `default_tags` set with `Project`, `Environment`, `ManagedBy`, `Repo`, `Owner`; no
  per-resource tag duplication unless adding `Name`.
- Providers pinned (`~> MAJOR.0`), Terraform `>= 1.10`, lock file committed for darwin_arm64,
  linux_amd64 and linux_arm64.
- Every `trivy:ignore` has a reason on the same line and still matches a real finding.

## 2. IAM
- App-stack roles: `path = "/<project>/app/"` and `permissions_boundary` = bootstrap
  `app_permissions_boundary_arn`. Without both, gha-apply's CreateRole is denied (and that's correct).
- Only `AmazonECSTaskExecutionRolePolicy` is attached as a managed policy; anything else is an inline
  `aws_iam_role_policy`, scoped to specific ARNs.
- Task role has no permissions unless the app calls AWS APIs.
- No `"*"` resources except where AWS requires it (`ecr:GetAuthorizationToken`, most `Describe*`),
  each with a comment saying so.
- `iam:PassRole` limited to specific roles with `iam:PassedToService`.
- Trust policies: OIDC roles check `aud` and an exact `sub` list built from `github_oidc_sub_prefix`
  (the repo uses immutable subject claims). Service roles trust only their service principal.
- Escalation paths: could any role created or edited here edit itself, the gha-* roles or the
  boundary, attach a broader policy, or be assumed by a CI role to borrow its access?
- Bootstrap changes: does gha-plan still get read-only access to everything the app stack plans?
  Does gha-apply still get exactly what the app stack applies (no more)?

## 3. Network and exposure
- Public subnets only, no NAT gateway or interface endpoints (SPEC non-goal, and a cost trap).
- `map_public_ip_on_launch = false`; the ECS service sets `assign_public_ip = true` instead.
- Default security group managed and emptied.
- `alb-sg` ingress: 443 and 80 only, only from Cloudflare IPv4 ranges (one rule per CIDR from the
  `cloudflare_ip_ranges` data source). Never `0.0.0.0/0` ingress. Egress only to `task-sg:8000`.
- `task-sg` ingress: 8000 only from `alb-sg`. Egress 443 to `0.0.0.0/0` is expected (ECR, logs,
  STS without NAT), with a justified skip.
- Check the rule count stays under the default 60 inbound rules per security group.

## 4. Encryption and secrets
- S3, ECR, CloudWatch Logs and Secrets Manager encrypted (AWS-managed keys are fine; CMK skips
  justified).
- No secret values in Terraform: no `aws_secretsmanager_secret_version` with real values, no
  sensitive variable defaults, no tokens in provider blocks (Cloudflare reads
  `CLOUDFLARE_API_TOKEN`).
- Container secrets, if any, via the task definition `secrets` block pointing at
  `<project>/app/*` (that's what the boundary allows).

## 5. Cloudflare and TLS
- Provider v5 resource names (`cloudflare_dns_record`, not `cloudflare_record`).
- ACM validation records are DNS-only (`proxied = false`), and `aws_acm_certificate_validation` gates
  the HTTPS listener.
- App record is `proxied = true`; Cloudflare SSL mode must be Full (strict), and the owner checks it
  if Terraform doesn't manage it.
- ACM cert has `create_before_destroy`.
- Listener: HTTPS with a TLS 1.3 policy (`ELBSecurityPolicy-TLS13-1-2-2021-06` or newer); 80
  redirects to 443 with `HTTP_301`.

## 6. ECS, ECR, ALB
- ECR: `IMMUTABLE` tags, `scan_on_push`, lifecycle (keep 10 tagged, expire untagged after 1 day),
  `force_delete = true`.
- Task definition: `runtime_platform` `ARM64`/`LINUX`, `readonlyRootFilesystem = true`, `user` set to
  the image's non-root UID, `APP_VERSION` = image tag, awslogs to `/ecs/<project>`, port 8000. CPU
  and memory combination valid for Fargate (256/512 default).
- Image reference uses the immutable tag (git SHA), never `latest`.
- Service: capacity provider `FARGATE_SPOT` when `use_spot` else `FARGATE` (Spot supports ARM64 on
  platform 1.4.0+), circuit breaker with rollback, depends on the listener, `assign_public_ip = true`.
- Target group `target_type = "ip"`, port 8000, health check `/health`, matcher 200, interval 15,
  healthy threshold 2; short `deregistration_delay` for fast teardown.
- ALB: `drop_invalid_header_fields = true`, `enable_deletion_protection = false`, access logs off
  with a justified skip.
- Container Insights off (justified skip).

## 7. Teardown
- Nothing blocks `make destroy`: no `prevent_destroy`, ALB deletion protection off, ECR
  `force_delete`, any S3 bucket in the app stack has `force_destroy`.
- Resources that leave cost behind after destroy (EIPs, snapshots, log groups with no retention) are
  either absent or deleted with the stack.
- Bootstrap state bucket keeps `force_destroy = false` on purpose.

## 8. Cost
- Flag anything that bills per hour: NAT gateway, interface endpoints, extra ALBs, extra public IPv4
  addresses (~$3.65/mo each), Container Insights, KMS CMKs ($1/mo each).
- Log retention set (7 days for app logs).
- `desired_count` 1 and Fargate size 0.25 vCPU / 0.5 GB unless the SPEC changed.

## 9. Plan safety
- Renames or moves have `moved` blocks; removed resources that must survive use `removed` with
  `lifecycle { destroy = false }`.
- `for_each` keys are stable values (CIDRs, names), not list indexes, so reordering doesn't recreate.
- Changes that force replacement of the ALB, target group, subnets or cert are called out with
  their downtime impact.
- Data sources that need credentials gha-plan doesn't have (check bootstrap's gha-plan policy).
