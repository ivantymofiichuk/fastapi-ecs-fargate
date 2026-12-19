# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

`SPEC.md` is the source of truth for scope, layout, security rules and milestones. This file is a short summary. If the two ever disagree, follow `SPEC.md` and point out the conflict.

## Status

Milestones 1 (app) and 2 (`app.yml`: lint, test, arm64 build, Trivy scan) are done. Next is milestone 3 (bootstrap), then the rest of the Terraform stacks (SPEC §9). The ECR `push` job waits for milestone 6. Check that a `Makefile` target exists before relying on it.

## Commands

- `make test`: ruff lint + format check, then pytest with coverage
- Single test: `cd app && uv run pytest tests/test_health.py::test_name -q`
- `make fmt`: auto-fix lint and formatting
- `make run`: build the arm64 image and run it on :8000, then `curl localhost:8000/health`
- Infra (planned): `make plan`, `make bootstrap`, `make deploy IMAGE_TAG=<sha>`, `make destroy`, `make nuke`. Every infra target fails fast unless `AWS_PROFILE` is set. Only `make plan` is yours to run; the rest change real AWS resources and are for the owner.

## Architecture in one screen

- **app/**: FastAPI (Python 3.12, uv, ruff, pytest). Only `GET /health`, returning `{"status":"ok","version":$APP_VERSION}`. Multi-stage, non-root, arm64 image on port 8000.
- **infra/bootstrap/**: applied once with local state. State bucket (`use_lockfile`), GitHub OIDC provider, CI roles, Budgets alert.
- **infra/app/**: VPC with public subnets only and no NAT, ECR, ECS Fargate Spot, ALB with HTTPS, CloudWatch logs.
- **DNS/TLS**: domain on Cloudflare, ACM validated via the Terraform `cloudflare` provider, proxied with Full (strict), and the ALB only accepts Cloudflare IP ranges.
- **CI**: OIDC only. Roles `gha-plan` (PRs and main), `gha-ecr-push` (main) and `gha-apply` (protected Environment, gated `workflow_dispatch`). Trivy is the only scanner.

## Rules

- Work on one SPEC §9 milestone at a time, as one small PR. Don't start the next until the current one is done.
- Before saying a milestone is done: run `make test`, plus `terraform fmt -check` and `terraform validate` for infra changes.
- Never run `terraform apply` or `destroy` (also denied in `.claude/settings.json`).
- Public repo: never commit account IDs, real tfvars (only `*.tfvars.example`), domain values or tokens.
- Tag everything through provider `default_tags`. Scanner skips need an inline justification.
- App-stack IAM roles: `path = "/<project>/app/"` and `permissions_boundary` from the bootstrap output. Only `AmazonECSTaskExecutionRolePolicy` may be attached; use inline policies for anything else.
- Keep `make destroy` working whenever you add a resource.
