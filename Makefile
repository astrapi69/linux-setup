# Makefile für linux-setup
# Security Hardening Toolkit für Debian/Ubuntu, Arch/Manjaro
#
# Verwendung: make <ziel>
#       make help        - alle Ziele anzeigen
#       make test        - alle Tests (bats + python)
#       make lint        - shellcheck + shfmt + bash -n
#       make audit       - Sicherheits-Audit ausführen
#       make harden      - Vollständiges Hardening
#       make fix TARGET=... - Gezielten Fix anwenden

SHELL := /bin/bash
REPO_ROOT := $(shell pwd)
SCRIPTS := $(REPO_ROOT)/scripts
TESTS_BATS := $(REPO_ROOT)/tests/bats
TESTS_PYTHON := $(REPO_ROOT)/tests/python

.PHONY: help test test-bats test-python lint lint-shellcheck lint-shfmt lint-syntax \
        audit harden fix verify verify-json verify-processes rollback-list rollback detect-os install-timer install-stack \
        gui clean ci deps

.DEFAULT_GOAL := help

# ---------------------------------------------------------------------------
# Hilfe
# ---------------------------------------------------------------------------
help: ## Zeigt alle verfügbaren Make-Ziele an
	@echo "linux-setup - Makefile"
	@echo "====================="
	@echo ""
	@echo "Verfügbare Ziele:"
	@awk 'BEGIN {FS = ":.*##"; printf "\n"} /^[a-zA-Z_-]+:.*?##/ { printf "  \033[36m%-20s\033[0m %s\n", $$1, $$2 }' $(MAKEFILE_LIST)
	@echo ""

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------
test: test-bats test-python ## Führt alle Tests aus (bats + python)

test-bats: ## Führt Bats-Shell-Tests aus
	@if command -v bats >/dev/null 2>&1; then \
		bats $(TESTS_BATS); \
	else \
		echo "FEHLER: 'bats' ist nicht installiert. Installiere es mit: sudo apt-get install bats"; \
		exit 1; \
	fi

test-python: ## Führt Python-Tests aus
	@if command -v python3 >/dev/null 2>&1; then \
		python3 -m pytest $(TESTS_PYTHON) -v; \
	else \
		echo "FEHLER: 'python3' ist nicht installiert."; \
		exit 1; \
	fi

# ---------------------------------------------------------------------------
# Linting & Syntax
# ---------------------------------------------------------------------------
lint: lint-shellcheck lint-shfmt lint-syntax ## Führt alle Lint-Prüfungen aus

lint-shellcheck: ## Führt shellcheck auf allen Shell-Skripten aus
	@if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck --severity=error $$(git ls-files '*.sh'); \
	else \
		echo "WARNUNG: 'shellcheck' nicht installiert. Überspringe."; \
	fi

lint-shfmt: ## Führt shfmt auf allen Shell-Skripten aus
	@if command -v shfmt >/dev/null 2>&1; then \
		shfmt -d $$(git ls-files '*.sh'); \
	else \
		echo "WARNUNG: 'shfmt' nicht installiert. Überspringe."; \
	fi

lint-syntax: ## Prüft Bash-Syntax auf allen Shell-Skripten (bash -n)
	@for s in $$(git ls-files '*.sh'); do \
		bash -n "$$s" || exit 1; \
	done
	@echo "Alle Shell-Skripte haben gültige Syntax."

# ---------------------------------------------------------------------------
# Provisioning & Sicherheit
# ---------------------------------------------------------------------------
audit: ## Führt ein Sicherheits-Audit aus (read-only, ändert nichts)
	sudo bash $(SCRIPTS)/provision-security.sh audit --profile desktop

harden: ## Führt vollständiges Hardening aus (installiert Pakete, Firewall, etc.)
	sudo bash $(SCRIPTS)/provision-security.sh harden --profile desktop

fix: ## Wendet einen gezielten Fix an. Beispiel: make fix TARGET=firewall.disabled
	@if [ -z "$(TARGET)" ]; then \
		echo "FEHLER: TARGET muss angegeben sein. Beispiel: make fix TARGET=firewall.disabled"; \
		exit 1; \
	fi
	sudo bash $(SCRIPTS)/provision-security.sh fix --fix $(TARGET)

verify: ## Führt verify-security.sh aus (menschenlesbarer Bericht)
	bash $(SCRIPTS)/verify-security.sh

verify-json: ## Führt verify-security-json.sh aus (JSON-Bericht)
	bash $(SCRIPTS)/verify-security-json.sh --json-out /tmp/linux_setup_security_report.json

verify-processes: ## Prüft laufende Prozesse auf verdächtige Indikatoren (Issue #58)
	bash $(SCRIPTS)/verify-processes.sh --allowlist $(CURDIR)/security/config/process-allowlist

rollback-list: ## Listet Config-Backups auf (Issue #70)
	sudo bash $(SCRIPTS)/rollback.sh --list

rollback: ## Stellt ein Backup wieder her. Beispiel: make rollback BACKUP=/var/backups/linux-setup/sshd_config_... TARGET=/etc/ssh/sshd_config
	@if [ -z "$(BACKUP)" ] || [ -z "$(TARGET)" ]; then \
		echo "FEHLER: BACKUP und TARGET müssen angegeben werden."; \
		exit 1; \
	fi
	sudo bash $(SCRIPTS)/rollback.sh --restore "$(BACKUP)" "$(TARGET)"

detect-os: ## Erkennt das Betriebssystem
	bash $(SCRIPTS)/detect_os.sh

install-timer: ## Installiert den Sicherheits-Report-Timer (systemd)
	sudo bash $(SCRIPTS)/install-security-timer.sh

install-stack: ## Installiert den vollständigen Security-Stack
	sudo bash $(SCRIPTS)/install-security.sh

gui: ## Startet die TUI-Grafische Oberfläche
	bash $(SCRIPTS)/linux-setup-ui.sh

# ---------------------------------------------------------------------------
# Chkrootkit
# ---------------------------------------------------------------------------
chkrootkit: ## Führt einen chkrootkit-Scan aus
	sudo bash $(SCRIPTS)/etc/cron.daily/chkrootkit.sh

# ---------------------------------------------------------------------------
# Reinigung
# ---------------------------------------------------------------------------
clean: ## Entfernt temporäre Dateien und Caches
	@rm -rf $(REPO_ROOT)/gui/__pycache__ \
	        $(REPO_ROOT)/docs/tmp.md \
	        $(REPO_ROOT)/.pytest_cache \
	        $(REPO_ROOT)/tests/python/.pytest_cache \
	        $(REPO_ROOT)/__pycache__ \
	        $(REPO_ROOT)/*.pyc \
	        $(REPO_ROOT)/**/*.pyc 2>/dev/null || true
	@echo "Temporäre Dateien entfernt."

# ---------------------------------------------------------------------------
# CI (alles was in der Pipeline läuft)
# ---------------------------------------------------------------------------
ci: lint test ## Führt alles aus, was in der CI geprüft wird (lint + test)
	@echo ""
	@echo "CI-Prüfungen abgeschlossen."

# ---------------------------------------------------------------------------
# Abhängigkeiten installieren (für Entwicklung)
# ---------------------------------------------------------------------------
deps: ## Installiert Entwicklungswerkzeuge (bats, shellcheck, shfmt, python3-pytest)
	sudo apt-get update
	sudo apt-get install -y bats shellcheck shfmt python3-pytest python3-jq
