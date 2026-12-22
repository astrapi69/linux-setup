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
  # Ubuntu has no packaged SSG content: download the matching datastream
  # from the ComplianceAsCode releases (issue #128).
  log "Downloading SCAP datastream for this distro..."
  # shellcheck source=/dev/null
  . /etc/os-release
  case "${ID:-}" in
    ubuntu) DS="ssg-ubuntu${VERSION_ID//./}-ds.xml" ;;
    debian) DS="ssg-debian${VERSION_ID%%.*}-ds.xml" ;;
    *)      DS="" ;;
  esac
  if [[ -n "$DS" ]]; then
    sudo install -d -m 0755 /usr/share/xml/scap/ssg/content
    if sudo curl -fsSL -o "/usr/share/xml/scap/ssg/content/$DS" \
        "https://github.com/ComplianceAsCode/content/releases/latest/download/$DS"; then
      log "✅ Datastream installed: $DS"
    else
      warn "Download failed; get $DS manually from"
      warn "https://github.com/ComplianceAsCode/content/releases and pass --datastream"
    fi
  else
    warn "No datastream for this distro; download content from"
    warn "https://github.com/ComplianceAsCode/content/releases and pass --datastream"
  fi
fi

log "Run a scan: bash scripts/compliance-scan.sh --profile cis"
