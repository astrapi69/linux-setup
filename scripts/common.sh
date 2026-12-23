#!/usr/bin/env bash
# scripts/common.sh
# Shared functions for distro detection, logging, and package management.
# Sourced by verify-security.sh and verify-security-json.sh.
# NOTE: Does NOT set -euo pipefail on purpose: it's a library, not a
# standalone script. Callers set their own shell options.

# Logging / output helpers
COLOR_OK="\033[32m"; COLOR_WARN="\033[33m"; COLOR_ERR="\033[31m"; COLOR_DIM="\033[90m"; COLOR_OFF="\033[0m"
ok()   { printf "${COLOR_OK}✔${COLOR_OFF} %s\n" "$*"; }
warn() { printf "⚠ ${COLOR_WARN}%s${COLOR_OFF}\n" "$*"; }
err()  { printf "✘ ${COLOR_ERR}%s${COLOR_OFF}\n" "$*"; }
dim()  { printf "${COLOR_DIM}%s${COLOR_OFF}\n" "$*"; }
log()  { printf '[%s] %s\n' "$(date '+%F %T')" "$*" >&2; }

# Detect OS ID (e.g., ubuntu, debian, arch, manjaro)
os_id() {
    . /etc/os-release 2>/dev/null || true
    echo "${ID:-unknown}"
}

# Detect package manager
pm_detect() {
    if command -v pacman >/dev/null 2>&1; then echo pacman; return; fi
    if command -v apt-get >/dev/null 2>&1 && command -v dpkg >/dev/null 2>&1; then echo apt; return; fi
    echo unknown
}

# Backward-compatible alias for existing callers
pm() {
    pm_detect
}

# Install packages based on detected package manager
pm_install() {
    case "$(pm_detect)" in
        pacman)
            sudo pacman -Syu --needed --noconfirm "$@"
            ;;
        apt)
            sudo apt-get update && sudo apt-get install -y "$@"
            ;;
        *)
            log "Unsupported distro: $(os_id)"
            exit 1
            ;;
    esac
}

# Package helpers
pkg_installed() {
    case "$(pm_detect)" in
        pacman) pacman -Qi "$1" >/dev/null 2>&1 ;;
        apt)    dpkg -s "$1" >/dev/null 2>&1 ;;
        *)      return 1 ;;
    esac
}

pkg_version() {
    case "$(pm_detect)" in
        pacman) pacman -Qi "$1" 2>/dev/null | awk -F': *' '/^Version/{print $2; exit}' ;;
        apt)    dpkg -s "$1" 2>/dev/null | awk -F': *' '/^Version/{print $2; exit}' ;;
        *)      echo "" ;;
    esac
}

suggest_install_line() {
    case "$(pm_detect)" in
        pacman) echo "sudo pacman -S --needed ${*}" ;;
        apt)    echo "sudo apt-get update && sudo apt-get install -y ${*}" ;;
        *)      echo "# Unsupported package manager" ;;
    esac
}

# Shared target lists
declare -a PKGS_BASE=(lynis rkhunter chkrootkit ufw fail2ban lsof iproute2 logrotate mailutils falco)
case "$(pm_detect)" in
  pacman) PKG_AUDIT=(audit) ;;
  apt)    PKG_AUDIT=(auditd audispd-plugins) ;;
  *)      PKG_AUDIT=() ;;
esac
PKGS=("${PKGS_BASE[@]}" "${PKG_AUDIT[@]+"${PKG_AUDIT[@]}"}")

# The Falco driver units are alternatives: one of them runs Falco, the
# others stay masked or disabled. Verification treats the group as one service.
FALCO_SERVICES=(
  falco.service
  falco-bpf.service
  falco-modern-bpf.service
)

SERVICES=(
  auditd.service
  fail2ban.service
  security-check.timer
)

BINARIES=(falco lynis rkhunter chkrootkit ufw fail2ban-client auditctl ss lsof mail)

# What an earlier layout of this project put on a system outside its code
# tree: a weekly audit timer and its service, and the two launchers in
# /usr/bin that its units started (issue #69 removed the design from the
# repository). harden stops and disables the units, then backs up and
# removes exactly these files; audit and plan name them. The tree itself
# (EARLIER_LAYOUT_TREE) is reported only: the user removes it.
EARLIER_LAYOUT_UNITS=(linux-setup-audit.timer linux-setup-audit.service)
EARLIER_LAYOUT_FILES=(
  /etc/systemd/system/linux-setup-audit.timer
  /etc/systemd/system/linux-setup-audit.service
  /usr/bin/linux-setup-backend
  /usr/bin/linux-setupd
)
EARLIER_LAYOUT_TREE=/opt/linux-setup

# backup_config <path>: copy a config file to the backup dir before it is
# changed (issue #70). Prints the created backup path; missing files are
# skipped silently. LS_BACKUP_DIR overrides the location (test seam).
backup_config() {
  local src="$1"
  [[ -f "$src" ]] || return 0
  local dir="${LS_BACKUP_DIR:-/var/backups/linux-setup}"
  install -d -m 0700 "$dir"
  local dst="$dir/$(basename -- "$src")_$(date +%F_%H%M%S)"
  cp -a -- "$src" "$dst"
  printf '%s\n' "$dst"
}

# backup_config_if_changed <path> <new-content-file>: backup_config only
# when the file differs from what is about to replace it, so a repeated run
# does not add one more copy of the same content. A missing file has no
# backup either. Works as root and, through sudo, as a normal user (the
# installers call sudo themselves); the backup is then made by a root shell
# that sources this file again.
backup_config_if_changed() {
  local src="$1" new="$2"
  [[ -f "$src" ]] || return 0
  ! cmp -s -- "$src" "$new" || return 0
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    backup_config "$src" >/dev/null
  else
    local envarg=()
    [[ -z "${LS_BACKUP_DIR:-}" ]] || envarg=(LS_BACKUP_DIR="$LS_BACKUP_DIR")
    sudo env "${envarg[@]+"${envarg[@]}"}" \
      bash -c 'source "$1" && backup_config "$2"' _ "${BASH_SOURCE[0]}" "$src" >/dev/null
  fi
}

# backup_drop_unchanged <backup> <path>: remove a backup made before a step
# when the step left <path> as it was. For steps whose result cannot be
# compared beforehand (ufw writes its own files). An empty <backup> (the file
# did not exist) is nothing to do.
backup_drop_unchanged() {
  local backup="$1" src="$2"
  [[ -n "$backup" && -f "$backup" ]] || return 0
  if cmp -s -- "$src" "$backup"; then
    rm -f -- "$backup"
  fi
}
