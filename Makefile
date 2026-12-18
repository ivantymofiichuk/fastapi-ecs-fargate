SHELL := /bin/bash
.DEFAULT_GOAL := help

APP_DIR     := app
IMAGE       := app
APP_VERSION ?= $(shell git rev-parse --short HEAD 2>/dev/null || echo dev)
PLATFORM    ?= linux/arm64
BOOTSTRAP   := infra/bootstrap
TF          ?= terraform

.PHONY: help lint fmt test build run require-profile infra-check bootstrap-init bootstrap-plan bootstrap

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

infra-check: ## terraform fmt -check + validate (no AWS access)
	$(TF) fmt -check -recursive infra
	$(TF) -chdir=$(BOOTSTRAP) init -backend=false -input=false >/dev/null
	$(TF) -chdir=$(BOOTSTRAP) validate

bootstrap-init: require-profile ## init the bootstrap stack (local state)
	$(TF) -chdir=$(BOOTSTRAP) init -input=false

bootstrap-plan: bootstrap-init ## plan the bootstrap stack to bootstrap.tfplan
	$(TF) -chdir=$(BOOTSTRAP) plan -input=false -out=bootstrap.tfplan

bootstrap: require-profile ## OWNER ONLY: apply the reviewed bootstrap.tfplan
	@test -f $(BOOTSTRAP)/bootstrap.tfplan || { echo "run make bootstrap-plan first" >&2; exit 1; }
	$(TF) -chdir=$(BOOTSTRAP) apply -input=false bootstrap.tfplan
	@rm -f $(BOOTSTRAP)/bootstrap.tfplan
