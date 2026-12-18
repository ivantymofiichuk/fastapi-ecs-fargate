# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Status

Greenfield. Only `SPEC.md` exists so far. It's the source of truth for scope, layout and acceptance criteria, and it's built in small milestone PRs (SPEC §9). The commands below are planned. Check that a target exists in the `Makefile` before you rely on it.

## Commands (planned, via Makefile)

Every infra target fails fast unless `AWS_PROFILE` is set. Never assume a default account.

- `make test`: ruff + pytest for `app/`
- Single test: `cd app && uv run pytest tests/test_health.py::test_name -q`
- Lint/format: `cd app && uv run ruff check . && uv run ruff format --check .`
- `make run`: build the image and run it locally on :8000, then `curl localhost:8000/health`
- `make plan`: `terraform plan` for `infra/app`
- `make bootstrap`, `make deploy IMAGE_TAG=<sha>`, `make destroy`, `make nuke`: these change real AWS resources. The owner runs them. Don't run them yourself.

## Architecture

- **app/**: a FastAPI service (Python 3.12, uv, ruff, pytest) whose only endpoint is `GET /health`, returning `{"status":"ok","version":$APP_VERSION}`. `APP_VERSION` is the image tag, which is the git SHA. Multi-stage, non-root, arm64 image on port 8000.
- **infra/bootstrap/**: applied once with local state. Holds the S3 state bucket (native `use_lockfile`, no DynamoDB), the GitHub OIDC provider, the CI IAM roles and the AWS Budgets alert. It outlives `make destroy`.
- **infra/app/**: S3 backend. VPC with **public subnets only, no NAT**: tasks get public IPs to reach ECR and logs, and `task-sg` accepts traffic only from `alb-sg`. Also ECR (immutable tags, `force_delete` so teardown works), ECS Fargate Spot (0.25 vCPU / 0.5 GB, 1 task), an ALB with HTTPS via ACM, and CloudWatch logs.
- **DNS/TLS**: the domain is on Cloudflare (no Route 53). The ACM cert is DNS-validated through the Terraform `cloudflare` provider. The record is proxied with Full (strict), and `alb-sg` only allows Cloudflare IP ranges. The Cloudflare token is in `CLOUDFLARE_API_TOKEN` locally and in Secrets Manager for CI. It never goes in GitHub secrets.
- **CI (.github/workflows/)**: OIDC only, with no stored AWS keys. There are three roles, each trusted for a narrow `sub` claim: `gha-plan` (read-only, PRs and main), `gha-ecr-push` (main only, one repo ARN) and `gha-apply` (only through the protected GitHub Environment, as a gated `workflow_dispatch` that applies the reviewed plan). Trivy is the only scanner (image, IaC misconfig, `uv.lock`), and fixable HIGH/CRITICAL findings fail the build. Actions are pinned by SHA. Fork PRs get no AWS access.

## Workflow

- Follow `SPEC.md`. Work on one phase (one SPEC §9 milestone) at a time, and don't start the next until the current one is done.
- Run the tests (`make test`, plus `terraform fmt -check` / `validate` for infra changes) before saying a phase is done.

## Conventions

- Public repo: never commit account IDs, real tfvars (only `*.tfvars.example`) or domain-specific values.
- Every resource is tagged through provider `default_tags` (`Project`, `Environment`, `ManagedBy`, `Repo`, `Owner`).
- Scanner skips need an inline justification comment.
- The stack is short-lived (create, verify, destroy), so keep `make destroy` working whenever you add resources.
