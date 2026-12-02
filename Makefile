# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
SHELL := /bin/bash
.SHELLFLAGS := -Eeu -o pipefail -c
.DEFAULT_GOAL := help

PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
VERSION_SCRIPT := scripts/release.sh
# Keep compilation cache local even if the caller exports another path.
export ZIG_LOCAL_CACHE_DIR
override ZIG_LOCAL_CACHE_DIR := $(CURDIR)/.zig-cache

.PHONY: help
help: ## Show scaffold workflow targets
	@awk '/^[a-zA-Z0-9_-]+:.*##/ { printf "%-20s %s\n", substr($$1, 1, length($$1)-1), substr($$0, index($$0, "##") + 3) }' $(MAKEFILE_LIST)

.PHONY: check-zig
check-zig: ## Require the minimum Zig version from build.zig.zon
	@sh scripts/check-zig.sh

.PHONY: doctor
doctor: check-zig ## Diagnose Zig and Git; no host tools are installed
	@for tool in zig git; do command -v $$tool >/dev/null && echo "$$tool: found" || echo "$$tool: missing"; done
	@zig version

.PHONY: init
init: check-zig ## Validate the dependency-free project; no installation or configuration needed
	@zig build check

.PHONY: check-format
check-format: check-zig ## Require zig fmt-clean source without rewriting it
	@zig fmt --check build.zig build.zig.zon src tests plugins

.PHONY: check-lint
check-lint: check-zig ## Compile CLI and tests; Zig static diagnostics are errors, not warnings
	@zig build check

.PHONY: check
check: check-format check-lint ## Check formatting and compiler diagnostics without installing

.PHONY: format
format: check-zig ## Format Zig source and package metadata
	@zig fmt build.zig build.zig.zon src tests plugins

test test-all test-unit test-integration release build check: export JEEVES_NO_UPDATE_CHECK := 1

.PHONY: test-integration
test-integration: check-zig ## Run isolated Zig executable scenarios and fake tools
	@mkdir -p .agents/plans/integration-tests
	@zig build test-integration

.PHONY: test-unit
test-unit: check-zig ## Run Zig tests and executable CLI contracts (including integration)
	@python3 scripts/test-zig-version.py
	@zig build test

.PHONY: test
test: test-unit ## Run all default contracts, including Zig integration

.PHONY: test-all
test-all: test ## Run all available tests (no external suites yet)

.PHONY: build
build: check-zig check test ## Wait for gates, then build release-safe binaries with commit-count version
	@version=$$($(VERSION_SCRIPT) build-version) || exit 2; \
	zig build -Doptimize=ReleaseSafe -Dversion="$$version"
	@mkdir -p bin
	@install -m 755 zig-out/bin/jeeves bin/jeeves
	@install -m 755 zig-out/bin/jeeves-spring-clean bin/jeeves-spring-clean
	@install -m 755 zig-out/bin/jeeves-session-learning bin/jeeves-session-learning

.PHONY: install
install: build ## Build with gates, then install jeeves binaries to BINDIR (default ~/.local/bin)
	@install -d "$(BINDIR)"
	@install -m 755 bin/jeeves "$(BINDIR)/jeeves"
	@install -m 755 bin/jeeves-spring-clean "$(BINDIR)/jeeves-spring-clean"
	@install -m 755 bin/jeeves-session-learning "$(BINDIR)/jeeves-session-learning"

.PHONY: uninstall
uninstall: ## Remove installed jeeves executables without building
	@rm -f -- "$(BINDIR)/jeeves" "$(BINDIR)/jeeves-spring-clean" "$(BINDIR)/jeeves-session-learning"

.PHONY: ci
ci: check test ## Run all checks and tests; no third-party dependencies to audit

.PHONY: dev
dev: check-zig ## Run the CLI in development mode; pass ARGS='--version' to select an option
	@zig build run -- $(ARGS)

.PHONY: clean
clean: ## Remove generated executable artifacts
	@rm -rf -- bin zig-out

.PHONY: clean-cache
clean-cache: ## Remove only project compilation cache; refuse symlinks and preserve global cache
	@test ! -L .zig-cache || { echo "Refusing symlink cache path: .zig-cache"; exit 2; }
	@rm -rf -- .zig-cache

.PHONY: version
version: ## Print commit-count version or explicit unknown fallback
	@$(VERSION_SCRIPT) version

.PHONY: major
major: ## Bump major in VERSION and reset minor without committing
	@$(VERSION_SCRIPT) major

.PHONY: minor
minor: ## Bump minor in VERSION without committing
	@$(VERSION_SCRIPT) minor

.PHONY: release
release: check-zig check test ## Build one local Apple Silicon macOS archive and SHA256SUMS; never tag or publish
	@mkdir -p .agents/plans/tmp
	@./scripts/package-release.py
	@./scripts/test-release.py

.PHONY: release-notes
release-notes: ## Print Markdown notes since the last release tag
	@tag=$$($(VERSION_SCRIPT) build-version); git-cliff --config cliff.toml --unreleased --tag "v$$tag"
