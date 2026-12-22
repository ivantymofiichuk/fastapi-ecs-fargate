# FastAPI on ECS Fargate: low cost, keyless CI/CD

[![app](https://github.com/ivantymofiichuk/fastapi-ecs-fargate/actions/workflows/app.yml/badge.svg)](https://github.com/ivantymofiichuk/fastapi-ecs-fargate/actions/workflows/app.yml)
[![infra](https://github.com/ivantymofiichuk/fastapi-ecs-fargate/actions/workflows/infra.yml/badge.svg)](https://github.com/ivantymofiichuk/fastapi-ecs-fargate/actions/workflows/infra.yml)

A small, production-shaped reference project. It runs a tiny FastAPI service (`GET /health`) on **ECS Fargate Spot (arm64)** behind an **ALB** and **Cloudflare**. Everything is built with **Terraform**, and **GitHub Actions** handles CI/CD through **OIDC only**, with no stored AWS keys. It costs about $1 a day while running and about $0 after `make destroy`.

The design choices, trade-offs and interview talking points are below. [`SPEC.md`](SPEC.md) is the source of truth for scope, and [`docs/architecture.md`](docs/architecture.md) walks through the request and CI flows.

## Architecture

```mermaid
flowchart LR
  subgraph GitHub
    GA[GitHub Actions<br/>app.yml / infra.yml]
    ENV{{Environment dev<br/>required reviewer<br/>main only}}
  end

  subgraph AWS["AWS (us-east-1)"]
    OIDC[IAM OIDC provider<br/>token.actions.githubusercontent.com]
    PLAN[gha-plan<br/>read-only]
    PUSH[gha-ecr-push<br/>one repo]
    APPLY[gha-apply<br/>app stack only]
    S3[(S3 state<br/>use_lockfile)]
    SM[(Secrets Manager<br/>Cloudflare tokens)]
    ECR[(ECR<br/>immutable tags)]

    subgraph VPC["VPC: public subnets only, no NAT"]
      ALB[ALB<br/>HTTPS, host rule]
      TASK[Fargate Spot task<br/>arm64, read-only root]
    end
    CW[CloudWatch Logs]
  end

  USER((User)) --> CF[Cloudflare<br/>proxy, Full strict]
  CF -->|443, Cloudflare IPs only| ALB
  ALB -->|8000, alb-sg only| TASK
  TASK --> CW
  TASK -.->|pull image| ECR

  GA -->|JWT| OIDC
  OIDC --> PLAN & PUSH
  GA --> ENV -->|JWT, sub = environment:dev| OIDC
  OIDC --> APPLY
  PLAN --> S3 & SM
  APPLY --> S3 & SM
  PUSH --> ECR
```

- **Request path:** user → Cloudflare (TLS, proxy) → ALB on 443, which accepts only Cloudflare's IP ranges and forwards only our hostname → the task on 8000, which accepts only the ALB's security group. Neither the ALB address nor the task's public IP answers directly.
- **CI path:**
  - Every PR gets fmt, validate, a Trivy scan and a `terraform plan` (as `gha-plan`), posted as a sanitized PR comment.
  - A merge to `main` pushes the scanned image to ECR (as `gha-ecr-push`).
  - Deploys are a manual `workflow_dispatch` that pauses for approval in the `dev` Environment, then applies exactly the reviewed plan (as `gha-apply`).

## Repository layout

```
app/                 FastAPI service, tests, multi-stage Dockerfile (non-root, arm64)
infra/bootstrap/     applied once, local state: state bucket, GitHub OIDC, 3 CI roles,
                     permissions boundary, Cloudflare token secrets, budget alert
infra/app/           S3 backend: VPC, ECR, ECS, ALB, ACM, Cloudflare DNS, logs
.github/workflows/   app.yml (lint, test, build, scan, push), infra.yml (checks, plan, gated apply)
.claude/skills/      tf-review: the same Terraform checks locally and in CI
docs/                architecture walkthrough
Makefile             every AWS-touching target refuses to run without AWS_PROFILE
```

## Quickstart

### Prerequisites
- An AWS account and a **named** CLI profile. Nothing assumes a default account.
- Terraform ≥ 1.10 (built with 1.17.3), Docker with buildx, [uv](https://docs.astral.sh/uv/), and the GitHub CLI.
- A domain on **Cloudflare** (the free plan is fine) and two API tokens for its zone:
  - **plan:** Zone:Read and DNS:Read
  - **apply:** Zone:Read and DNS:Edit

### 1. App, locally
```bash
make test                      # ruff + pytest
make run                       # build the arm64 image, run it read-only on :8000
curl localhost:8000/health     # {"status":"ok","version":"<sha>"}
```

### 2. Bootstrap (once)
```bash
cp infra/bootstrap/terraform.tfvars.example infra/bootstrap/terraform.tfvars   # fill in
# If the repo uses immutable OIDC subject claims, set github_oidc_sub_prefix to:
gh api repos/<owner>/<repo>/actions/oidc/customization/sub --jq .sub_claim_prefix

export AWS_PROFILE=<profile>
make bootstrap-plan            # review it
make bootstrap                 # applies the reviewed plan file

# Token values go in only through the CLI: never git, tfvars or state
read -rs TOKEN; aws secretsmanager put-secret-value --secret-id fastapi-ecs-fargate/cloudflare/plan-token  --secret-string "$TOKEN"
read -rs TOKEN; aws secretsmanager put-secret-value --secret-id fastapi-ecs-fargate/cloudflare/apply-token --secret-string "$TOKEN"; unset TOKEN
```

### 3. GitHub settings
- **Repo variables:**
  - `AWS_REGION`
  - `AWS_PLAN_ROLE_ARN` and `AWS_ECR_PUSH_ROLE_ARN` (from `terraform -chdir=infra/bootstrap output`)
  - `TF_STATE_BUCKET`
  - `TF_VAR_OWNER`, `TF_VAR_DOMAIN_NAME` and `TF_VAR_CLOUDFLARE_ZONE_ID`
- **Environment `dev`:** a required reviewer, deployment branches limited to `main`, and the variable `AWS_APPLY_ROLE_ARN`.
- **Ruleset on `main`:** require a pull request, block force pushes and deletion.
- **Cloudflare:** SSL/TLS mode **Full (strict)**. It's zone-wide, so it's set by hand, not in Terraform.

### 4. First deploy
```bash
cp infra/app/terraform.tfvars.example infra/app/terraform.tfvars                 # fill in
terraform -chdir=infra/bootstrap output -raw app_backend_config > infra/app/backend.hcl
read -rs CLOUDFLARE_API_TOKEN; export CLOUDFLARE_API_TOKEN                        # the apply token

make deploy-ecr                                   # creates only the ECR repo (it's in the same stack)
make push   IMAGE_TAG=$(git rev-parse HEAD)       # build + push the arm64 image
make deploy IMAGE_TAG=$(git rev-parse HEAD)       # everything else; waits until the task is healthy
curl https://<your-domain>/health
```

### 5. The CI/CD loop afterwards
1. Open a PR. CI posts the plan comment and runs every check.
2. Merge. `app.yml` pushes `fastapi-ecs-fargate:<sha>` to ECR.
3. Go to Actions → **infra** → Run workflow on `main` with `image_tag=<sha>`. Review the plan in the run, approve `dev`, and it applies that plan.

### 6. Teardown
```bash
make destroy          # removes infra/app: everything billable (ECR images included)
make teardown-check   # read-only: lists anything left; only bootstrap should remain
make nuke             # optional: destroy, then empty the state bucket and remove bootstrap too
NUKE_DRY_RUN=1 make nuke   # shows what nuke would delete, deletes nothing
```
After `make destroy`, a redeploy is step 4 again, starting with `make deploy-ecr`.

## Cost notes

us-east-1 list prices, checked on 2026-12-22 against the [AWS price list](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonECS/current/us-east-1/index.json) and the [ELB](https://aws.amazon.com/elasticloadbalancing/pricing/), [VPC](https://aws.amazon.com/vpc/pricing/) and [Secrets Manager](https://aws.amazon.com/secrets-manager/pricing/) pricing pages. Months are 730 hours.

| Item | Rate | Per month while running |
|---|---|---|
| ALB | $0.0225/h + $0.008/LCU-h (≈0 LCU at demo traffic) | ≈ $16.43 |
| Public IPv4 × 3 (2 for the ALB, 1 for the task) | $0.005/h each | ≈ $10.95 |
| Fargate arm64, 0.25 vCPU / 0.5 GB | $0.03238/vCPU-h + $0.00356/GB-h = $0.0099/h on demand | ≈ $7.21 on demand, **≈ $2.20–3.60 on Spot** (50–70% off) |
| Secrets Manager × 2 (bootstrap) | $0.40/secret | $0.80 |
| ECR (one ~57 MB image), CloudWatch Logs (7-day retention), S3 state, Budgets | | < $0.25 |
| Cloudflare | free plan | $0 |
| **Total** | | **≈ $30–32/month (≈ $1/day)** |

After `make destroy`: about **$0.85/month** (the two secrets plus cents of S3). After `make nuke`: $0. Data transfer out goes through Cloudflare and stays inside AWS's 100 GB/month free allowance at demo traffic.

The biggest items are the ALB and public IPv4 addresses, not compute. That's why there's no NAT gateway: about $32/month plus data processing, more than everything else combined.

## Security choices and trade-offs

**Network: public subnets only, no NAT** (SPEC §4.3)
- Tasks get a public IP to reach ECR, CloudWatch Logs and STS. Nothing can reach them: `task-sg` accepts port 8000 only from `alb-sg`.
- `alb-sg` accepts 80 and 443 only from Cloudflare's published IPv4 ranges, one rule per range from the `cloudflare_ip_ranges` data source.
- Cloudflare's IP ranges are shared by all its customers, so anyone could point their own Cloudflare hostname at this ALB. The HTTPS listener therefore forwards **only our hostname** and returns 404 for anything else.
- **For production:** private subnets, with NAT or VPC endpoints (interface endpoints cost about $7–8/month each per AZ), plus Cloudflare Authenticated Origin Pulls or a WAF.

**Keyless CI with three narrowly trusted roles**
- **Trust:** GitHub signs a JWT. STS checks the issuer, `aud = sts.amazonaws.com` and an exact `sub` list.
- **Immutable subject claims:** the repo uses GitHub's immutable subject claims, so `sub` contains the owner and repo **IDs**. A deleted-and-recreated repo with the same name can't assume the roles.
- **The three roles:**
  - `gha-plan`: PRs and main. Read-only. It reads state and writes only the lock file.
  - `gha-ecr-push`: main only. It can push to **one** repository and can't pull, create or delete. The IAM policy simulation shows `implicitDeny` on every other repo.
  - `gha-apply`: only `environment:dev`, which has a required reviewer and accepts runs from `main` only. Its apply job applies exactly the plan artifact from the same run.

**No privilege escalation through IAM**
- App roles live under the IAM path `/fastapi-ecs-fargate/app/` and must carry a **permissions boundary**. The boundary allows only ECR pull on our repo, log writes to our log group, and app secrets.
- `gha-apply` can create or edit only roles under that path that carry the boundary. It can attach only `AmazonECSTaskExecutionRolePolicy`, can't touch the `gha-*` roles or the boundary, and is explicitly denied `sts:AssumeRole` on app roles. Without that deny, it could create a role that trusts itself.

**Secrets**
- There are no AWS keys anywhere.
- The only third-party secrets are the two Cloudflare tokens, held in Secrets Manager. Each CI role can read exactly one of them, and the values never enter git, tfvars or Terraform state.

**Supply chain and scanning**
- Every action is pinned by commit SHA. Dependabot covers actions, uv and Docker; the Python base image gets patch and digest updates only.
- Trivy scans the image, `uv.lock` and the Terraform, and fixable HIGH/CRITICAL findings fail the build.
- The pushed image is the exact tar that was scanned; nothing is rebuilt between scan and push.

**Accepted Trivy skips** (each is inline, with its reason)

| Check | Where | Why it's accepted |
|---|---|---|
| AWS-0053 | ALB internet-facing | By design: Cloudflare ranges only, and the host rule |
| AWS-0104 | task egress 443 to 0.0.0.0/0 | No NAT or endpoints: AWS APIs over public HTTPS |
| AWS-0178 | no VPC flow logs | Cost per GB, and no ingress except from the ALB |
| AWS-0034 | Container Insights off | Cost; one setting turns it on |
| AWS-0033, 0017, 0098, 0132 | AWS-managed keys for ECR, Logs, Secrets Manager and S3 (no CMK) | Each CMK is about $1/month plus key-policy upkeep, for a demo |
| AWS-0089 | no state bucket access logs | Would need a second bucket; state is versioned and IAM-restricted |

**Known, accepted:** the account ID (inside ARNs), the domain and the zone ID can appear in public Actions logs, because GitHub prints variables at the top of each step before masks exist. None of them are credentials. The plan PR comment never includes values.

## Interview talking points

- **OIDC end to end:**
  - Why keyless beats rotated access keys.
  - What each claim means, and why `sub` scoping (and immutable `sub` claims) stop other repos or a re-created repo from assuming the role.
  - Why plan, push and apply are separate roles, and why apply sits behind an Environment that accepts only `main`.
- **Public-only networking:** what it costs and what it risks, how the security groups plus the Cloudflare range and Host-header controls close the gap, and what changes for production.
- **The IAM escalation fix:** a role allowed to manage `<project>-*` roles could have edited itself. Paths, a boundary, an attach allow-list and an explicit `AssumeRole` deny close every route.
- **Cost engineering:** ALB and public IPv4 dominate. NAT and interface endpoints would cost more than the whole stack. Graviton plus Spot is about 70% cheaper for compute.
- **Lessons from building it:**
  - A stacked PR merged into its already-merged base branch left deployed code missing from `main`. Fix: auto-delete head branches, and check that `main` matches what's deployed.
  - Immutable OIDC `sub` claims silently broke a classic trust policy.
  - A wrong region variable surfaced as `AccessDenied` on a secret.
  - The push job's digest lookup kept needing pull rights until it switched to `ecr:BatchGetImage`, so the push role stayed push-only.
  - Log masking can't hide values GitHub prints before the mask exists.

## Next steps (deliberately out of scope)
- Tighten `gha-plan` and `gha-apply` from service-wide actions to the exact API calls (deferred; escalation is already closed).
- Deploy by image **digest** instead of tag; sign images (cosign) and verify on deploy.
- Cloudflare WAF and rate limits, or Authenticated Origin Pulls (mTLS) to the ALB.
- Private subnets with VPC endpoints for production; more than one task, with autoscaling.
