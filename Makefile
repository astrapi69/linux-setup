# Makefile for linux-setup
# Security hardening toolkit for Debian/Ubuntu (apt-based provisioner),
# with pacman support in the shared helpers.
#
# Usage: make <target>
#       make help        - show all targets
#       make test        - all tests (bats + python)
#       make lint        - shellcheck + shfmt + bash -n
#       make audit       - run the read-only security audit
#       make harden      - full hardening
#       make fix TARGET=... - apply a targeted fix

SHELL := /bin/bash
REPO_ROOT := $(shell pwd)
SCRIPTS := $(REPO_ROOT)/scripts
TESTS_BATS := $(REPO_ROOT)/tests/bats
TESTS_PYTHON := $(REPO_ROOT)/tests/python

.PHONY: help test test-bats test-python lint lint-shellcheck lint-shfmt lint-syntax \
        audit harden fix verify verify-json verify-processes rollback-list rollback detect-os install-timer install-stack \
        gui tui chkrootkit clean ci deps

.DEFAULT_GOAL := help

# ---------------------------------------------------------------------------
# Help
# ---------------------------------------------------------------------------
help: ## Show all available make targets
	@echo "linux-setup - Makefile"
	@echo "====================="
	@echo ""
	@echo "Available targets:"
	@awk 'BEGIN {FS = ":.*##"; printf "\n"} /^[a-zA-Z_-]+:.*?##/ { printf "  \033[36m%-20s\033[0m %s\n", $$1, $$2 }' $(MAKEFILE_LIST)
	@echo ""

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------
test: test-bats test-python ## Run all tests (bats + python)

test-bats: ## Run the bats shell tests
	@if command -v bats >/dev/null 2>&1; then \
		bats $(TESTS_BATS); \
	else \
		echo "ERROR: 'bats' is not installed. Install it with: sudo apt-get install bats"; \
		exit 1; \
	fi

test-python: ## Run the python tests
	@if command -v python3 >/dev/null 2>&1; then \
		python3 -m pytest $(TESTS_PYTHON) -v; \
	else \
		echo "ERROR: 'python3' is not installed."; \
		exit 1; \
	fi

# ---------------------------------------------------------------------------
# Linting & syntax
# ---------------------------------------------------------------------------
lint: lint-shellcheck lint-shfmt lint-syntax ## Run all lint checks

lint-shellcheck: ## Run shellcheck on all shell scripts
	@if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck --severity=error $$(git ls-files '*.sh'); \
	else \
		echo "WARNING: 'shellcheck' not installed. Skipping."; \
	fi

lint-shfmt: ## Run shfmt on all shell scripts
	@if command -v shfmt >/dev/null 2>&1; then \
		shfmt -d $$(git ls-files '*.sh'); \
	else \
		echo "WARNING: 'shfmt' not installed. Skipping."; \
	fi

lint-syntax: ## Check bash syntax on all shell scripts (bash -n)
	@for s in $$(git ls-files '*.sh'); do \
		bash -n "$$s" || exit 1; \
	done
	@echo "All shell scripts have valid syntax."

# ---------------------------------------------------------------------------
# Provisioning & security
# ---------------------------------------------------------------------------
audit: ## Run the security audit (read-only, changes nothing)
	sudo bash $(SCRIPTS)/provision-security.sh audit --profile desktop

harden: ## Run full hardening (installs packages, firewall, baselines, ...)
	sudo bash $(SCRIPTS)/provision-security.sh harden --profile desktop

fix: ## Apply a targeted fix. Example: make fix TARGET=firewall.disabled
	@if [ -z "$(TARGET)" ]; then \
		echo "ERROR: TARGET is required. Example: make fix TARGET=firewall.disabled"; \
		exit 1; \
	fi
	sudo bash $(SCRIPTS)/provision-security.sh fix --fix $(TARGET)

verify: ## Run verify-security.sh (human-readable report)
	bash $(SCRIPTS)/verify-security.sh

verify-json: ## Run verify-security-json.sh (JSON report)
	bash $(SCRIPTS)/verify-security-json.sh

verify-processes: ## Check running processes for suspicious indicators (issue #58)
	bash $(SCRIPTS)/verify-processes.sh --allowlist $(CURDIR)/security/config/process-allowlist

rollback-list: ## List config backups (issue #70)
	sudo bash $(SCRIPTS)/rollback.sh --list

rollback: ## Restore a backup onto the file it was taken from. Example: make rollback BACKUP=sshd_config_... TARGET=/etc/ssh/sshd_config
	@if [ -z "$(BACKUP)" ] || [ -z "$(TARGET)" ]; then \
		echo "ERROR: BACKUP and TARGET are required."; \
		exit 1; \
	fi
	sudo bash $(SCRIPTS)/rollback.sh --restore "$(BACKUP)" "$(TARGET)"

detect-os: ## Detect the operating system
	bash $(SCRIPTS)/detect_os.sh

install-timer: ## Install the canonical security-check timer (systemd)
	sudo bash $(SCRIPTS)/install-security-timer.sh

# harden is the one way linux-setup installs its security stack.
install-stack: harden ## Install the full security stack (the same as make harden)

gui: ## Start the Qt GUI dashboard (poetry run linux-setup-gui)
	poetry run linux-setup-gui

tui: ## Start the TUI menu (whiptail)
	bash $(SCRIPTS)/linux-setup-ui.sh

# ---------------------------------------------------------------------------
# Chkrootkit
# ---------------------------------------------------------------------------
chkrootkit: ## Run a chkrootkit scan
	sudo bash $(REPO_ROOT)/etc/cron.daily/chkrootkit.sh

# ---------------------------------------------------------------------------
# Cleanup
# ---------------------------------------------------------------------------
clean: ## Remove temporary files and caches
	@rm -rf $(REPO_ROOT)/gui/__pycache__ \
	        $(REPO_ROOT)/docs/tmp.md \
	        $(REPO_ROOT)/.pytest_cache \
	        $(REPO_ROOT)/tests/python/.pytest_cache \
	        $(REPO_ROOT)/__pycache__ \
	        $(REPO_ROOT)/*.pyc \
	        $(REPO_ROOT)/**/*.pyc 2>/dev/null || true
	@echo "Temporary files removed."

# ---------------------------------------------------------------------------
# CI (everything the pipeline checks)
# ---------------------------------------------------------------------------
ci: lint test ## Run everything CI checks (lint + test)
	@echo ""
	@echo "CI checks completed."

# ---------------------------------------------------------------------------
# Development dependencies
# ---------------------------------------------------------------------------
deps: ## Install development tooling (bats, shellcheck, shfmt, pytest, jq)
	sudo apt-get update
	sudo apt-get install -y bats shellcheck shfmt python3-pytest python3-jq
