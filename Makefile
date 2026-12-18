SHELL := /bin/bash
.DEFAULT_GOAL := help

APP_DIR     := app
IMAGE       := app
APP_VERSION ?= $(shell git rev-parse --short HEAD 2>/dev/null || echo dev)
PLATFORM    ?= linux/arm64

.PHONY: help lint fmt test build run

help: ## List targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  %-8s %s\n", $$1, $$2}'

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
