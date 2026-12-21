#!/usr/bin/env bash
set -euo pipefail

# install-openscap.sh — optional OpenSCAP scanner + SCAP content (issue #76).
# NOT part of default harden; compliance scanning is opt-in.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "${SCRIPT_DIR}/common.sh"

log "Installing OpenSCAP scanner..."
case "$(pm_detect)" in
  apt)
    sudo apt-get update
    sudo apt-get install -y libopenscap8 openscap-scanner \
      || sudo apt-get install -y libopenscap8
    # SCAP content: packaged on Debian (ssg-deb); on Ubuntu it may need a
    # manual download from ComplianceAsCode/content releases.
    sudo apt-get install -y ssg-deb || sudo apt-get install -y ssg-debian || true
    ;;
  pacman)
    sudo pacman -S --needed --noconfirm openscap scap-security-guide
    ;;
  *)
    err "Unsupported package manager for OpenSCAP installation"
    exit 1
    ;;
esac

if ls /usr/share/xml/scap/ssg/content/*-ds.xml >/dev/null 2>&1; then
  log "✅ SCAP datastreams available under /usr/share/xml/scap/ssg/content/"
else
  warn "No SCAP datastream found. Download the matching content for your"
  warn "distro from https://github.com/ComplianceAsCode/content/releases"
  warn "and pass it via: compliance-scan.sh --datastream <file>"
fi

log "Run a scan: bash scripts/compliance-scan.sh --profile cis"
