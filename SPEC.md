# SPEC: FastAPI on ECS Fargate, low cost, keyless CI/CD

Status: v0.2 (2026-12-18). Decisions in §10 are confirmed. CLAUDE.md summarizes this spec for Claude Code; if they ever disagree, this file wins.

## 1. Goal

A small, production-shaped reference project for a portfolio and interviews:

- A tiny Python FastAPI service with a `/health` endpoint, tests and a Dockerfile.
- AWS infrastructure in Terraform: ECR, ECS Fargate and an Application Load Balancer, in **public subnets only** (no NAT gateway).
- GitHub Actions for tests, image build, `terraform plan` and security scans. It authenticates to AWS with **OIDC**, so no keys are stored.
- A README with an architecture diagram, cost notes and a one-command teardown.

### Non-goals
- Private subnets, NAT gateways or VPC endpoints (left out on purpose to keep cost down; see §4.3).
- Databases, autoscaling beyond one task, multiple environments, blue/green deploys.
- Unreviewed applies. CI plans on every PR; apply only runs through a gated `workflow_dispatch` behind a protected GitHub Environment (§6.4).

## 2. Repository layout

```
.
├── app/
│   ├── src/app/main.py          # FastAPI app
│   ├── tests/test_health.py
│   ├── pyproject.toml           # uv-managed, ruff + pytest config
│   ├── uv.lock
│   └── Dockerfile
├── infra/
│   ├── bootstrap/               # one-time: state bucket, GitHub OIDC provider, CI roles
│   └── app/                     # VPC, ECR, ECS, ALB, logs, IAM for tasks
├── .github/workflows/
│   ├── app.yml                  # lint, test, build, scan, push image
│   └── infra.yml                # fmt, validate, lint, scan, plan
├── docs/architecture.md         # Mermaid diagram (also embedded in README)
├── Makefile                     # deploy / destroy / plan helpers
├── README.md
└── SPEC.md
```

## 3. Application

### 3.1 API contract
| Method | Path      | Response                                            |
|--------|-----------|-----------------------------------------------------|
| GET    | `/health` | `200 {"status": "ok", "version": "<git sha>"}`       |

- `version` comes from the `APP_VERSION` env var, set to the image tag. It is `"dev"` when unset.
- No other endpoints are needed. FastAPI's `/docs` can stay on.

### 3.2 Tooling
- Python 3.12, plain `uvicorn` (no `[standard]` extras), `uv` for dependencies and the lockfile, `ruff` (lint + format), `pytest` with FastAPI `TestClient`.
- Served by `uvicorn` on port **8000**.

### 3.3 Tests
- `/health` returns 200 and the expected JSON.
- `version` reflects `APP_VERSION` when set.
- Coverage is reported. There's no hard gate for now.

### 3.4 Dockerfile
- Multi-stage build: a builder installs locked deps with `uv`, and the runtime is `python:3.12-slim`.
- Runs as a **non-root** user with a fixed UID. No build tools or cache in the final layer.
- Base image pinned by digest. Dependabot or Renovate keeps it current.
- `.dockerignore` excludes tests, `.git` and local envs.
- Target image size under 80 MB compressed (as ECR reports it; the slim base alone is ~140 MB uncompressed).

## 4. Infrastructure (Terraform)

### 4.1 General
- Terraform `>= 1.10` (needed for S3-native state locking). The AWS provider is pinned to the current major at implementation time.
- No hardcoded account IDs. Use `data.aws_caller_identity` where an ID is needed.
- `default_tags` on the provider: `Project`, `Environment=demo`, `ManagedBy=terraform`, `Repo`, `Owner`.
- Inputs: `aws_region`, `project_name`, `image_tag`, `github_repo` (bootstrap), `domain_name`, `cloudflare_zone_id`, `container_cpu/memory`, `desired_count`, `use_spot`.
- Providers: `aws` and `cloudflare` (DNS records, ACM validation, Cloudflare IP ranges). The Cloudflare token comes from `CLOUDFLARE_API_TOKEN` and is never in code or tfvars.
- Outputs: `alb_dns_name`, `ecr_repository_url`, `ecs_cluster_name`, `ecs_service_name`, and the CI role ARNs (bootstrap).

### 4.2 Bootstrap stack (`infra/bootstrap`, local state, applied once)
- **State bucket**: versioning on, SSE (SSE-S3 by default, KMS optional), all public access blocked, a TLS-only bucket policy, and `use_lockfile = true` (no DynamoDB).
- **GitHub OIDC provider**: `token.actions.githubusercontent.com` with audience `sts.amazonaws.com`.
- **CI roles**, each with a trust policy that checks both `aud` and `sub`:
  - `gha-plan`: `sub` = `repo:<owner>/<repo>:pull_request` and `repo:<owner>/<repo>:ref:refs/heads/main`. Permissions are read-only for the resources in the app stack, plus read/write on the state key and lock file only. It starts from a scoped read-only policy, not `AdministratorAccess`.
  - `gha-ecr-push`: `sub` = `repo:<owner>/<repo>:ref:refs/heads/main` only (or the `environment:` claim if an Environment is used). Permissions: `ecr:GetAuthorizationToken`, plus push actions on **this one repository ARN** only.
  - `gha-apply`: `sub` = `repo:<owner>/<repo>:environment:<protected-env>` only, so it can be assumed only by a job running in the protected Environment with required reviewers. Permissions cover the app stack resources and the state key, scoped to the `Project` tag where AWS allows it. It can also read the Cloudflare token from its one Secrets Manager ARN.
- `max_session_duration` is 1 hour.

### 4.3 App stack (`infra/app`, S3 backend)
**Network**
- A VPC (/16) with **2 public subnets in 2 AZs** (the ALB needs two AZs), an IGW and one public route table.
- No NAT gateway. Tasks get `assign_public_ip = true` so they can reach ECR, CloudWatch Logs and STS over the internet.
- The trade-off is written down: tasks get public IPs, but **no inbound traffic reaches them except from the ALB**, which is enforced by the security groups. Production would use private subnets with NAT or VPC endpoints. Interface endpoints (~$7–8/mo each, per AZ) would cost more than this whole project.

**Security groups**
- `alb-sg`: inbound 443 and 80 **only from Cloudflare IP ranges** (from the `cloudflare` provider's IP ranges data source). Outbound only to `task-sg` on 8000.
- `task-sg`: inbound 8000 **only from `alb-sg`**. Outbound 443 to `0.0.0.0/0` for the AWS APIs.

**ECR**
- `image_tag_mutability = IMMUTABLE`, `scan_on_push = true`, encryption (AES256, KMS optional).
- Lifecycle policy: keep the last 10 tagged images and expire untagged ones after 1 day.
- `force_delete = true`, so the one-command teardown works. This is acceptable for a demo and is documented.

**ECS**
- A cluster with Container Insights **off** to save cost (note how to turn it on).
- Task definition: Fargate, `linux/arm64` (Graviton is cheaper), 0.25 vCPU / 0.5 GB, `readonlyRootFilesystem = true`, a non-root user, `APP_VERSION` env, and the awslogs driver.
- Service: `desired_count = 1`, the capacity provider `FARGATE_SPOT` when `use_spot = true` (default), else `FARGATE`. The deployment circuit breaker is on with rollback.
- Execution role: AWS managed `AmazonECSTaskExecutionRolePolicy`, scoped down where practical. The task role is empty, since the app calls no AWS APIs.
- Every app-stack IAM role uses the path `/<project>/app/` and the bootstrap permissions boundary (`app_permissions_boundary_arn`). `gha-apply` can only create or edit roles under that path that carry the boundary, and it can attach only `AmazonECSTaskExecutionRolePolicy`, so it can't escalate through IAM.

**ALB**
- Internet-facing. HTTPS listener on 443 with the ACM certificate, forwarding to a target group (`target_type = ip`, port 8000). The HTTP listener on 80 redirects to 443.
- Health check: `GET /health`, matcher 200, interval 15s, healthy threshold 2.
- `drop_invalid_header_fields = true`, deletion protection off (for teardown), access logs off (for cost, documented as a scanner skip).

**DNS and TLS**
- The domain is on Cloudflare; there is no Route 53.
- The ACM certificate is DNS-validated through Terraform `cloudflare_record` resources.
- The app record is proxied through Cloudflare with SSL mode **Full (strict)**, so traffic is encrypted end to end.
- The Cloudflare API token lives in `CLOUDFLARE_API_TOKEN` locally and in AWS Secrets Manager for CI. It is never stored in GitHub secrets.

**Logging**
- A CloudWatch log group `/ecs/<project>` with 7-day retention.

**Cost guardrail**
- An AWS Budgets monthly budget (default $30) with an email alert at 80% and 100%. The email comes from a variable and is never committed.

## 5. Security baseline
- No long-lived AWS credentials anywhere: not in GitHub secrets, the repo or the Makefile. The only third-party secret (the Cloudflare token) is in Secrets Manager.
- Encryption at rest on: S3 state, ECR, CloudWatch Logs (default encryption).
- Least privilege: separate plan, push and apply roles, trust policies scoped to repo + ref, and no wildcard resources except where AWS requires them (`ecr:GetAuthorizationToken`).
- If the app ever needs secrets: AWS Secrets Manager, referenced through the task definition `secrets` block, with the execution role allowed `secretsmanager:GetSecretValue` on that one ARN.
- Scanner skips have to be inline, with a justification (e.g. `#trivy:ignore:<check-id>` followed by the reason, such as access logs off for cost in demo).

## 6. CI/CD (GitHub Actions)

### 6.1 Common rules
- Default `permissions: contents: read`. Jobs that assume an AWS role add `id-token: write`.
- Third-party actions are pinned by **commit SHA**. Dependabot keeps actions, pip and Docker current.
- Credentials come from `aws-actions/configure-aws-credentials` with `role-to-assume` from a repo **variable** (not a secret; an ARN isn't sensitive, but it's kept out of code).
- Fork PRs get no AWS access. Jobs that need AWS are skipped when `github.event.pull_request.head.repo.fork` is true.
- `concurrency` groups cancel superseded runs.

### 6.2 `app.yml` (paths: `app/**`)
| Trigger       | Jobs |
|---------------|------|
| PR, push main | `lint` (ruff), `test` (pytest), `build` (buildx, arm64), `scan` (Trivy on the image and on `uv.lock`: fails on fixable HIGH/CRITICAL) |
| push main     | `push`: assume `gha-ecr-push`, tag with the **git SHA**, push to ECR |

### 6.3 `infra.yml` (paths: `infra/**`)
| Trigger       | Jobs |
|---------------|------|
| PR, push main | `fmt` (`terraform fmt -check`), `validate`, `scan` (Trivy IaC misconfiguration: fails on findings that aren't skipped), `plan` (assume `gha-plan`, run plan, post the summary as a PR comment, upload the plan artifact) |
| `workflow_dispatch` | `apply`: runs in the protected Environment (required reviewers), assumes `gha-apply`, and applies the reviewed plan artifact from `main` |

- SARIF from Trivy is uploaded to GitHub code scanning (free for public repos).

### 6.4 Deploy flow (manual by design)
1. Merge to `main`, and CI pushes `app:<sha>` to ECR.
2. The owner starts the `apply` workflow with `IMAGE_TAG=<sha>`. A required reviewer approves the Environment, and the job applies the reviewed plan.
3. Fallback: the owner can run `make deploy IMAGE_TAG=<sha>` locally with their own `AWS_PROFILE`. Claude Code never runs apply (denied in `.claude/settings.json`).

### 6.5 Interview talking points to cover in the README
- How the OIDC trust works: GitHub signs a JWT, STS validates the issuer, audience and `sub`, and returns short-lived credentials.
- Why `sub` scoping matters (any repo could otherwise assume the role), and why plan, push and apply are split into separate roles, with apply gated by an Environment.
- Why the network is public-only, and what changes for production.

## 7. Makefile
Every target fails fast if `AWS_PROFILE` is unset. Nothing assumes a default account.

| Target          | Action |
|-----------------|--------|
| `make test`     | ruff + pytest locally |
| `make run`      | docker build + run on :8000 |
| `make bootstrap`| apply `infra/bootstrap` (one-time) |
| `make plan`     | `terraform plan` for `infra/app` |
| `make deploy`   | `terraform apply` for `infra/app` with `IMAGE_TAG` |
| `make destroy`  | **one-command teardown** of `infra/app` (ECR included, via `force_delete`) |
| `make nuke`     | `destroy` and then bootstrap teardown (empties the versioned state bucket first; asks for confirmation) |

## 8. README requirements
- What it is, and a quickstart (prerequisites, bootstrap, deploy, curl `/health`, destroy).
- A **Mermaid architecture diagram**: GitHub Actions → OIDC → IAM roles → ECR; User → Cloudflare (proxy, TLS) → ALB → ECS task in public subnets → CloudWatch Logs.
- **Cost notes** (us-east-1, on-demand list prices, to be re-checked when written):
  - ALB: ~$16.50/mo base + LCU (≈$0 at demo traffic)
  - Public IPv4: ~$3.65/mo each × 3 (2 for the ALB, 1 for the task) ≈ $11
  - Fargate 0.25 vCPU / 0.5 GB arm64: ~$7/mo on-demand, ~$2–3 on Spot
  - ECR, logs, S3 state, one Secrets Manager secret: ~$1
  - Cloudflare: free plan
  - **Total ≈ $30–35/mo while running, $0 after `make destroy`** (apart from cents for the state bucket)
- Security choices and their trade-offs (§4.3, §5), plus the talking points (§6.5).

## 9. Acceptance criteria and milestones
Each milestone is one small PR with a conventional-commit title.

1. **App**: `make test` passes, `make run` and then `curl localhost:8000/health` returns 200, and the image is non-root and under 80 MB compressed.
2. **app.yml**: green on a PR, and a fixable HIGH CVE fails the scan job.
3. **Bootstrap**: the state bucket and OIDC roles exist, and a GitHub job can `aws sts get-caller-identity` with the plan role and no secrets set.
4. **App infra**: `make deploy` brings up the service, `curl https://<domain>/health` returns 200 with the SHA, and neither the task's public IP nor the ALB answers except through Cloudflare.
5. **infra.yml**: PRs get a plan comment, Trivy IaC scan is clean (or skipped with a justification), and a gated `apply` run works only after Environment approval.
6. **Push on main**: a merge produces `app:<sha>` in ECR, and the push role can't touch other repos.
7. **README**: the diagram, cost notes and quickstart are done, and `make destroy` leaves no billable app resources (checked with Cost Explorer or Tag Editor by the `Project` tag).

## 10. Decisions (confirmed 2026-12-18)
1. Region: `us-east-1` default via `var.aws_region`. Profile is supplied through `AWS_PROFILE`.
2. State: S3 backend with native locking, created by the bootstrap stack.
3. OIDC provider and CI roles: in Terraform (bootstrap), not created by hand.
4. CI: plan on every PR; apply only through a gated `workflow_dispatch` in a protected Environment. Local `make deploy` is the fallback.
5. Scanner: Trivy only (image, IaC misconfiguration, `uv.lock`). Fixable HIGH/CRITICAL fails the build.
6. Python 3.12 + uv + ruff + pytest.
7. HTTPS on: domain on Cloudflare, ACM certificate validated via the Terraform `cloudflare` provider, proxied with Full (strict), and the ALB accepts only Cloudflare IP ranges.
8. 0.25 vCPU / 0.5 GB arm64, 1 task, Fargate Spot.
9. A $30/mo AWS Budgets alert.
10. A public GitHub repo. The README is written for an interview audience.
