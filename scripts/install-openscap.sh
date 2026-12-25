#!/usr/bin/env bash
set -euo pipefail

# install-openscap.sh - optional OpenSCAP scanner + SCAP content (issue #76).
# NOT part of default harden; compliance scanning is opt-in.
#
# The content comes from the distribution's own packages only: ssg-debderived
# (Ubuntu) or ssg-debian (Debian), which install
# /usr/share/xml/scap/ssg/content/ssg-<distro><release>-ds.xml. There is no
# download fallback: the ComplianceAsCode release assets are unsigned archives
# (checksum files only, no signature), not a ds.xml per distribution.
#
# Before anything is installed the script checks that the package of this
# release really carries the datastream of this release. A release without
# content ends with exit 1 and a message; nothing is installed.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "${SCRIPT_DIR}/common.sh"
# shellcheck source=./ssg-content.sh
source "${SCRIPT_DIR}/ssg-content.sh"

no_content() {
  err "$1"
  err "No SCAP content for $(ssg_os_label) in the distribution packages; nothing was installed."
  err "Pass your own datastream to scripts/compliance-scan.sh with --datastream when content exists."
  exit 1
}

has_candidate() {
  local cand
  cand="$(LC_ALL=C apt-cache policy "$1" 2>/dev/null | awk '/Candidate:/ {print $2; exit}')"
  [[ -n "$cand" && "$cand" != "(none)" ]]
}

DS_NAME="$(ssg_datastream_name)" || no_content "Cannot tell the distribution release from ${SSG_OS_RELEASE}."

log "Installing OpenSCAP scanner..."
case "$(pm_detect)" in
  apt)
    CONTENT_PKG="$(ssg_content_package)" \
      || no_content "$(ssg_os_field ID) has no packaged SCAP content (ssg-debderived is for Ubuntu, ssg-debian for Debian)."
    sudo apt-get update

    # The scanner package: openscap-scanner (Ubuntu, Debian 13), openscap-utils
    # on releases that still ship it under that name (Debian 12).
    SCANNER_PKG=""
    for cand in openscap-scanner openscap-utils; do
      if has_candidate "$cand"; then SCANNER_PKG="$cand"; break; fi
    done
    [[ -n "$SCANNER_PKG" ]] || no_content "No OpenSCAP scanner package (openscap-scanner, openscap-utils) is available."
    has_candidate "$CONTENT_PKG" || no_content "Package $CONTENT_PKG is not available."

    # Look into the package before installing: does it carry this release's datastream?
    DL_DIR="$(mktemp -d)"
    trap 'rm -rf -- "$DL_DIR"' EXIT
    (cd "$DL_DIR" && apt-get download "$CONTENT_PKG") >/dev/null \
      || no_content "Could not download package $CONTENT_PKG to inspect it."
    DEB_FILE="$(ls "$DL_DIR"/*.deb 2>/dev/null | head -1 || true)"
    [[ -n "$DEB_FILE" ]] || no_content "Could not download package $CONTENT_PKG to inspect it."
    DEB_LIST="$(dpkg-deb -c "$DEB_FILE")"
    if ! grep -q "/${DS_NAME}\$" <<<"$DEB_LIST"; then
      no_content "Package $CONTENT_PKG does not contain ${DS_NAME}."
    fi

    sudo apt-get install -y "$SCANNER_PKG" "$CONTENT_PKG"
    ;;
  pacman)
    sudo pacman -S --needed --noconfirm openscap scap-security-guide
    ;;
  *)
    err "Unsupported package manager for OpenSCAP installation"
    exit 1
    ;;
esac

if [[ -e "${SSG_CONTENT_DIR}/${DS_NAME}" ]]; then
  log "SCAP datastream available: ${SSG_CONTENT_DIR}/${DS_NAME}"
else
  err "${DS_NAME} is not under ${SSG_CONTENT_DIR} after the installation."
  exit 1
fi

log "Run a scan: bash scripts/compliance-scan.sh   (see: oscap info --profiles ${SSG_CONTENT_DIR}/${DS_NAME})"
