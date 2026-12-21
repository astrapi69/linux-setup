#!/usr/bin/env bash
# scripts/common.sh
# Shared functions for distro detection, logging, and package management.
# Sourced by verify-security.sh and verify-security-json.sh to avoid duplication.

set -euo pipefail

# --- Logging / output helpers ---
COLOR_OK="\033[32m"; COLOR_WARN="\033[33m"; COLOR_ERR="\033[31m"; COLOR_DIM="\033[90m"; COLOR_OFF="\033[0m"
ok()   { printf "${COLOR_OK}✔${COLOR_OFF} %s\n" "$*"; }
warn() { printf "⚠ ${COLOR_WARN}%s${COLOR_OFF}\n" "$*"; }
err()  { printf "✘ ${COLOR_ERR}%s${COLOR_OFF}\n" "$*"; }
dim()  { printf "${COLOR_DIM}%s${COLOR_OFF}\n" "$*"; }
log()  { printf '[%s] %s\n' "$(date '+%F %T')" "$*" >&2; }

# --- OS / package-manager detection ---
os_id() {
    . /etc/os-release 2>/dev/null || true
    echo "${ID:-unknown}"
}

pm_detect() {
    if command -v pacman >/dev/null 2>&1; then echo pacman; return; fi
    if command -v apt-get >/dev/null 2>&1 && command -v dpkg >/dev/null 2>&1; then echo apt; return; fi
    echo unknown
}

# --- Package helpers ---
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

# --- Shared target lists ---
declare -a PKGS_BASE=(lynis rkhunter chkrootkit ufw fail2ban lsof iproute2 logrotate mailutils falco)
case "$(pm_detect)" in
  pacman) PKG_AUDIT=(audit) ;;
  apt)    PKG_AUDIT=(auditd audispd-plugins) ;;
  *)      PKG_AUDIT=() ;;
esac
PKGS=("${PKGS_BASE[@]}" "${PKG_AUDIT[@]}")

SERVICES=(
  falco.service
  falco-bpf.service
  falco-modern-bpf.service
  auditd.service
  fail2ban.service
  security-check.timer
)

BINARIES=(falco lynis rkhunter chkrootkit ufw fail2ban-client auditctl ss lsof mail)
