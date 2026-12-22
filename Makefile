SHELL := /bin/bash
.DEFAULT_GOAL := help

APP_DIR     := app
IMAGE       := app
APP_VERSION ?= $(shell git rev-parse --short HEAD 2>/dev/null || echo dev)
PLATFORM    ?= linux/arm64
BOOTSTRAP   := infra/bootstrap
APP_STACK   := infra/app
STACKS      := $(BOOTSTRAP) $(APP_STACK)
TF          ?= terraform

.PHONY: help lint fmt test build run require-profile infra-check bootstrap-init bootstrap-plan bootstrap \
	app-init app-plan app-apply push deploy destroy require-image-tag require-cf-token \
	deploy-ecr teardown-check nuke

help: ## List targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  %-16s %s\n", $$1, $$2}'

lint: ## ruff lint + format check
	cd $(APP_DIR) && uv run ruff check . && uv run ruff format --check .

fmt: ## auto-fix lint and format
	cd $(APP_DIR) && uv run ruff check --fix . && uv run ruff format .

test: lint ## lint, then pytest with coverage
	cd $(APP_DIR) && uv run pytest

build: ## build the container image (arm64)
	docker build --platform $(PLATFORM) -t $(IMAGE):$(APP_VERSION) $(APP_DIR)

run: build ## build and run locally on :8000
	docker run --rm --name $(IMAGE) -p 8000:8000 -e APP_VERSION=$(APP_VERSION) \
		--read-only $(IMAGE):$(APP_VERSION)

# ---- infra ----
# Every target that talks to AWS needs an explicit AWS_PROFILE: never a default account.
require-profile:
	@test -n "$(AWS_PROFILE)" || { echo "AWS_PROFILE is not set: export AWS_PROFILE=<profile> first" >&2; exit 1; }

infra-check: ## terraform fmt -check + validate, all stacks (no AWS access)
	$(TF) fmt -check $$(git ls-files -co --exclude-standard -- 'infra/*.tf')
	@for s in $(STACKS); do \
	  echo "== $$s"; \
	  $(TF) -chdir=$$s init -backend=false -input=false >/dev/null && $(TF) -chdir=$$s validate || exit 1; \
	done

bootstrap-init: require-profile ## init the bootstrap stack (local state)
	$(TF) -chdir=$(BOOTSTRAP) init -input=false

bootstrap-plan: bootstrap-init ## plan the bootstrap stack to bootstrap.tfplan
	$(TF) -chdir=$(BOOTSTRAP) plan -input=false -out=bootstrap.tfplan

bootstrap: require-profile ## OWNER ONLY: apply the reviewed bootstrap.tfplan
	@test -f $(BOOTSTRAP)/bootstrap.tfplan || { echo "run make bootstrap-plan first" >&2; exit 1; }
	$(TF) -chdir=$(BOOTSTRAP) apply -input=false bootstrap.tfplan
	@rm -f $(BOOTSTRAP)/bootstrap.tfplan

app-init: require-profile ## init infra/app with the S3 backend (needs infra/app/backend.hcl)
	@test -f $(APP_STACK)/backend.hcl || { echo "missing $(APP_STACK)/backend.hcl: terraform -chdir=$(BOOTSTRAP) output -raw app_backend_config > $(APP_STACK)/backend.hcl" >&2; exit 1; }
	$(TF) -chdir=$(APP_STACK) init -input=false -backend-config=backend.hcl

# The app stack's cloudflare provider reads CLOUDFLARE_API_TOKEN (read-only token is enough for plan).
require-cf-token:
	@test -n "$$CLOUDFLARE_API_TOKEN" || { echo "CLOUDFLARE_API_TOKEN is not set (read -rs CLOUDFLARE_API_TOKEN; export CLOUDFLARE_API_TOKEN)" >&2; exit 1; }

require-image-tag:
	@test -n "$(IMAGE_TAG)" || { echo "IMAGE_TAG is required, e.g. IMAGE_TAG=$$(git rev-parse HEAD)" >&2; exit 1; }

app-plan: require-image-tag require-cf-token app-init ## plan infra/app with IMAGE_TAG to app.tfplan (read-only)
	$(TF) -chdir=$(APP_STACK) plan -input=false -var image_tag=$(IMAGE_TAG) -out=app.tfplan

app-apply: require-profile ## OWNER ONLY: apply the reviewed app.tfplan
	@test -f $(APP_STACK)/app.tfplan || { echo "run make app-plan first" >&2; exit 1; }
	$(TF) -chdir=$(APP_STACK) apply -input=false app.tfplan
	@rm -f $(APP_STACK)/app.tfplan

push: require-profile require-image-tag ## OWNER ONLY: build the arm64 image and push it to ECR as IMAGE_TAG
	@git diff --quiet HEAD -- $(APP_DIR) || echo "warning: $(APP_DIR)/ has uncommitted changes; the image won't match IMAGE_TAG" >&2
	@repo=$$($(TF) -chdir=$(APP_STACK) output -raw ecr_repository_url) && \
	  registry=$${repo%%/*} && region=$$(cut -d. -f4 <<<"$$registry") && \
	  aws ecr get-login-password --region "$$region" | docker login --username AWS --password-stdin "$$registry" && \
	  docker build --platform $(PLATFORM) -t "$$repo:$(IMAGE_TAG)" $(APP_DIR) && \
	  docker push "$$repo:$(IMAGE_TAG)"

deploy: require-profile require-image-tag require-cf-token app-init ## OWNER ONLY: check IMAGE_TAG is in ECR, then plan + apply (asks to confirm)
	@repo=$$($(TF) -chdir=$(APP_STACK) output -raw ecr_repository_url) && region=$$(cut -d. -f4 <<<"$${repo%%/*}") && \
	  aws ecr describe-images --region "$$region" --repository-name "$${repo#*/}" --image-ids imageTag=$(IMAGE_TAG) >/dev/null || \
	  { echo "image $(IMAGE_TAG) is not in ECR: run make push IMAGE_TAG=$(IMAGE_TAG) first" >&2; exit 1; }
	$(TF) -chdir=$(APP_STACK) apply -input=false -var image_tag=$(IMAGE_TAG)

# A fresh stack (or one after `make destroy`) has no ECR repo to push to yet: create just that first.
deploy-ecr: require-profile require-cf-token app-init ## OWNER ONLY: first deploy step, create only the ECR repo
	$(TF) -chdir=$(APP_STACK) apply -input=false -var image_tag=0000000 \
	  -target=aws_ecr_repository.app -target=aws_ecr_lifecycle_policy.app

teardown-check: require-profile ## read-only: list app resources still in AWS (after destroy, only bootstrap)
	@scripts/teardown-check.sh

nuke: require-profile require-cf-token ## OWNER ONLY: destroy app, empty the state bucket, destroy bootstrap (asks first)
	@TF="$(TF)" scripts/nuke.sh

# image_tag is a required variable even for destroy; any valid SHA works because nothing gets created.
destroy: require-profile require-cf-token ## OWNER ONLY: tear down infra/app (ECR images included); asks to confirm
	$(TF) -chdir=$(APP_STACK) destroy -input=false -var image_tag=$${IMAGE_TAG:-0000000}
