#!/usr/bin/env bash
set -euo pipefail

# install-usbguard.sh — optional USB device allowlisting (issue #77).
# NOT part of default harden.
#
# ⚠️ Lockout risk: a wrong policy can block your keyboard/mouse. The
# initial policy is generated from CURRENTLY ATTACHED devices — review
# /etc/usbguard/rules.conf before enabling on remote/headless machines.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "${SCRIPT_DIR}/common.sh"

log "Installing USBGuard..."
case "$(pm_detect)" in
  apt)
    sudo apt-get update
    sudo apt-get install -y usbguard
    ;;
  pacman)
    sudo pacman -S --needed --noconfirm usbguard
    ;;
  *)
    err "Unsupported package manager for USBGuard installation"
    exit 1
    ;;
esac

if command -v usbguard >/dev/null 2>&1; then
  if [[ ! -f /etc/usbguard/rules.conf ]]; then
    log "Generating initial policy from attached devices"
    RULES_TMP="$(mktemp)"
    usbguard generate-policy > "$RULES_TMP"
    sudo install -D -m 0600 "$RULES_TMP" /etc/usbguard/rules.conf
    rm -f "$RULES_TMP"
    warn "Review /etc/usbguard/rules.conf — a wrong policy can lock out input devices"
  fi
  sudo systemctl daemon-reload
  sudo systemctl enable --now usbguard
  log "✅ USBGuard enabled"
fi
