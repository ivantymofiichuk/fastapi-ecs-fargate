# Architecture walkthrough

The README has the diagram and the reasoning. This page follows one request and one change through the system.

## A request to `/health`

1. **DNS:** the app hostname is a **proxied** Cloudflare CNAME to the ALB, so the visitor resolves to Cloudflare's edge, never to AWS.
2. **Edge TLS:** Cloudflare terminates the visitor's TLS, then opens a new HTTPS connection to the ALB. In **Full (strict)** mode it verifies the ALB's ACM certificate for the hostname.
3. **ALB ingress:** `alb-sg` allows 443 (and 80, which only redirects) from Cloudflare's IPv4 ranges only.
4. **Listener:** the HTTPS listener uses `ELBSecurityPolicy-TLS13-1-2-2021-06`. Its default action is a **404**. A single rule forwards requests whose `Host` is our hostname to the target group, which keeps other Cloudflare customers from fronting this ALB.
5. **Target:** the target group (type `ip`, port 8000) sends the request to the task's ENI. `task-sg` allows 8000 only from `alb-sg`. The task's public IP exists only for outbound calls (ECR, CloudWatch Logs, STS), because there's no NAT.
6. **App:** uvicorn runs as UID 10001 on a read-only root filesystem and answers `{"status":"ok","version":"<git sha>"}`. `version` is the image tag, set as `APP_VERSION` in the task definition.
7. **Health checks:** the ALB checks `/health` every 15 s, and 2 passes make a target healthy. ECS replaces unhealthy tasks, and the deployment circuit breaker rolls back failed deploys.

## A change, from PR to production

1. **PR:** `app.yml` (for `app/**`) runs lint, test, the arm64 build and Trivy on the image and `uv.lock`. `infra.yml` (for `infra/**`) runs fmt, validate, the Trivy IaC scan plus the `tf-review` checks, and a plan:
   - The plan job assumes `gha-plan` through OIDC, using `sub = …:pull_request`.
   - It reads the Cloudflare **read-only** token from Secrets Manager.
   - It plans with the image tag that's running now, read from the deployed task definition, so the comment shows infrastructure drift only.
   - The PR comment lists actions and resource addresses, never values.
2. **Merge:** the `main` ruleset requires a PR. On `main`, `app.yml` pushes **the same image tar that was scanned** as `fastapi-ecs-fargate:<sha>`, using `gha-ecr-push` (`sub = …:ref:refs/heads/main`). It reads the tag's existence and digest with `ecr:BatchGetImage` only.
3. **Deploy:** go to Actions → **infra** → Run workflow on `main`, optionally with `image_tag=<sha>`.
   - The `plan` job runs, then the `apply` job targets the `dev` Environment and **pauses for a required reviewer**. `dev` only accepts runs from `main`.
   - After approval, `apply` assumes `gha-apply` (`sub = …:environment:dev`, the only claim it trusts), reads the Cloudflare **edit** token, and applies the saved plan from the same run. Terraform rejects the plan if state changed in the meantime.
   - ECS rolls the service and waits for steady state.
4. **Bootstrap changes** (roles, boundary, state bucket) are applied locally by the owner, with `make bootstrap-plan` then `make bootstrap`. Bootstrap state is local by design, so CI never plans or applies it.

## Who can do what

- **Owner (local `AWS_PROFILE`):** bootstrap, first deploy, `push`, `deploy`, `destroy`, `nuke`.
- **`gha-plan`:** read-only on the app stack's services, IAM reads under `/fastapi-ecs-fargate/app/`, read state, write the lock, read the plan token.
- **`gha-ecr-push`:** `GetAuthorizationToken`, plus the six push actions on `repository/fastapi-ecs-fargate` only.
- **`gha-apply`:**
  - Manage the app stack's services (networking-only EC2, ECS, ELB, logs, ACM, the project ECR repo).
  - Manage IAM only under `/fastapi-ecs-fargate/app/`, with the boundary, and attach only `AmazonECSTaskExecutionRolePolicy`.
  - Explicitly denied boundary changes and `sts:AssumeRole` on app roles.
  - Read state, write state and the lock, and read the edit token.
- **App task roles:** whatever the permissions boundary allows, at most. The task role itself has no policies.
