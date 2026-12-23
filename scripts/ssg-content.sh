#!/usr/bin/env bash
# ssg-content.sh - helpers shared by install-openscap.sh and compliance-scan.sh:
# which SCAP datastream (ComplianceAsCode "ssg" content) belongs to the running
# distribution release, and which distribution package carries it.
# A library: sourced, sets no shell options.
#
# Test seams: LS_OS_RELEASE (os-release file), LS_SSG_CONTENT_DIR (content dir).

SSG_OS_RELEASE="${LS_OS_RELEASE:-/etc/os-release}"
SSG_CONTENT_DIR="${LS_SSG_CONTENT_DIR:-/usr/share/xml/scap/ssg/content}"

# ssg_os_field FIELD: value of an os-release field, empty when absent.
ssg_os_field() {
  (
    ID="" VERSION_ID=""
    # shellcheck source=/dev/null
    . "$SSG_OS_RELEASE" 2>/dev/null || true
    case "$1" in
      ID) printf '%s' "${ID:-}" ;;
      VERSION_ID) printf '%s' "${VERSION_ID:-}" ;;
    esac
  )
}

# ssg_os_label: "ubuntu 26.04" (for messages).
ssg_os_label() {
  printf '%s %s' "$(ssg_os_field ID)" "$(ssg_os_field VERSION_ID)"
}

# ssg_datastream_name: file name of the datastream of this release, e.g.
# ssg-ubuntu2404-ds.xml or ssg-debian12-ds.xml. Fails when the release is unknown.
ssg_datastream_name() {
  local id ver
  id="$(ssg_os_field ID)"
  ver="$(ssg_os_field VERSION_ID)"
  case "$id" in
    ubuntu) [[ -n "$ver" ]] || return 1; printf 'ssg-ubuntu%s-ds.xml' "${ver//./}" ;;
    debian) [[ -n "$ver" ]] || return 1; printf 'ssg-debian%s-ds.xml' "${ver%%.*}" ;;
    "") return 1 ;;
    *) printf 'ssg-%s-ds.xml' "$id" ;;
  esac
}

# ssg_content_package: the Debian-family package that carries the content.
ssg_content_package() {
  case "$(ssg_os_field ID)" in
    ubuntu) printf 'ssg-debderived' ;;
    debian) printf 'ssg-debian' ;;
    *) return 1 ;;
  esac
}
