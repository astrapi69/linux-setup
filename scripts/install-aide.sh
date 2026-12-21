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
if [[ -f "${REPO_ROOT}/security/config/aide.conf" ]]; then
  log "Installing tuned aide.conf"
  sudo install -D -m 0644 "${REPO_ROOT}/security/config/aide.conf" /etc/aide/aide.conf
fi

# Initialize the baseline database if missing
AIDE_DB="/var/lib/aide/aide.db"
if command -v aide >/dev/null 2>&1 && [[ ! -f "$AIDE_DB" ]]; then
  log "Initializing AIDE baseline database (this can take a while)"
  if sudo aide --init; then
    if [[ -f "${AIDE_DB}.new" ]]; then
      sudo mv "${AIDE_DB}.new" "$AIDE_DB"
    fi
    log "✅ AIDE baseline initialized: $AIDE_DB"
  else
    warn "AIDE initialization failed; run 'sudo aide --init' manually"
  fi
fi
