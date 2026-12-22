#!/usr/bin/env bash
set -euo pipefail

# install-aide.sh — install AIDE file integrity monitoring (issue #75).
# Installs the package, the tuned config, and initializes the baseline
# database if none exists. Called by provision-security.sh harden.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=./common.sh
source "${SCRIPT_DIR}/common.sh"

log "Installing AIDE..."
case "$(pm_detect)" in
  apt)
    sudo apt-get update
    sudo apt-get install -y aide aide-common
    ;;
  pacman)
    sudo pacman -S --needed --noconfirm aide
    ;;
  *)
    err "Unsupported package manager for AIDE installation"
    exit 1
    ;;
esac

# Tuned configuration
AIDE_CONF="${LS_AIDE_CONF:-/etc/aide/aide.conf}"
if [[ -f "${REPO_ROOT}/security/config/aide.conf" ]]; then
  log "Installing tuned aide.conf"
  sudo install -D -m 0644 "${REPO_ROOT}/security/config/aide.conf" "$AIDE_CONF"
  # AIDE 0.19 removed the 'database' directive; validate before use (#140).
  if command -v aide >/dev/null 2>&1; then
    sudo aide --config-check --config "$AIDE_CONF" || warn "aide config validation failed"
  fi
fi

# Initialize the baseline database if missing
AIDE_DB="/var/lib/aide/aide.db"
if command -v aide >/dev/null 2>&1 && [[ ! -f "$AIDE_DB" ]]; then
  log "Initializing AIDE baseline database (this can take a while)"
  if sudo aide --config "$AIDE_CONF" --init; then
    if [[ -f "${AIDE_DB}.new" ]]; then
      sudo mv "${AIDE_DB}.new" "$AIDE_DB"
    fi
    log "✅ AIDE baseline initialized: $AIDE_DB"
  else
    warn "AIDE initialization failed; run 'sudo aide --init' manually"
  fi
fi

# Weekly check timer (issue #75): install check-aide.sh root-owned (#63
# pattern) and enable the canonical weekly unit from security/systemd/.
LS_LIB="/usr/local/lib/linux-setup/scripts"
sudo install -d -m 0755 -o root -g root "$LS_LIB"
sudo install -m 0755 -o root -g root "${SCRIPT_DIR}/check-aide.sh" "$LS_LIB/check-aide.sh"
sudo install -D -m 0644 "${REPO_ROOT}/security/systemd/aide-check.service" /etc/systemd/system/aide-check.service
sudo install -D -m 0644 "${REPO_ROOT}/security/systemd/aide-check.timer" /etc/systemd/system/aide-check.timer
sudo systemctl daemon-reload
sudo systemctl enable --now aide-check.timer
log "✅ Weekly AIDE check timer enabled (Sun 04:00)"
