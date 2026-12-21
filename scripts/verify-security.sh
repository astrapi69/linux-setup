#!/usr/bin/env bash
set -euo pipefail

# verify-security.sh — Check packages, services, and Falco rules
# Works on Manjaro/Arch (pacman) and Debian/Ubuntu (apt/dpkg)

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "${SCRIPT_DIR}/common.sh"

# --- Start report ---
echo "== linux-setup security verification =="
echo "OS: $(os_id)   PM: $(pm_detect)"
echo

# --- Package checks ---
missing_pkgs=()
ok_pkgs=()
echo "== Checking packages =="
if [[ "$(pm_detect)" == "unknown" ]]; then
  err "Unsupported distro (need pacman or apt)"
else
  for p in "${PKGS[@]}"; do
    if pkg_installed "$p"; then
      v="$(pkg_version "$p")"
      ok_pkgs+=("$p")
      ok "$p installed${v:+ (version $v)}"
    else
      missing_pkgs+=("$p")
      err "$p missing"
    fi
  done
  if ((${#missing_pkgs[@]})); then
    echo
    warn "Install missing packages with:"
    echo "$(suggest_install_line "${missing_pkgs[@]}")"
  fi
fi
echo

# --- Binary checks ---
echo "== Checking key binaries =="
BINARIES_LOCAL=(falco lynis rkhunter chkrootkit ufw fail2ban-client auditctl ss lsof mail)
missing_bins=()
ok_bins=()
for b in "${BINARIES_LOCAL[@]}"; do
  if command -v "$b" >/dev/null 2>&1; then ok_bins+=("$b"); ok "$b found"; else missing_bins+=("$b"); warn "$b not found in PATH"; fi
done
echo

# --- Service checks ---
echo "== Checking services =="
services_running=()
services_stopped=()
services_notfound=()
for svc in "${SERVICES[@]}"; do
  if systemctl list-unit-files "$svc" >/dev/null 2>&1; then
    if systemctl is-active --quiet "$svc"; then
      services_running+=("$svc")
      ok "$svc is running"
    else
      services_stopped+=("$svc")
      err "$svc is not running"
    fi
  else
    services_notfound+=("$svc")
    warn "$svc not installed"
  fi
done
echo

# --- Falco rules validation ---
echo "== Validating Falco local rules =="
RULE="/etc/falco/falco_rules.local.yaml"
if command -v falco >/dev/null 2>&1; then
  if [[ -f "$RULE" ]]; then
    if falco --validate "$RULE" >/dev/null 2>&1; then
      ok "Falco local rules validate ($RULE)"
    else
      err "Falco rule validation failed ($RULE)"
      falco --validate "$RULE" || true
    fi
  else
    warn "No local rules at $RULE (optional)"
  fi
else
  warn "Falco binary not present; skipping validation"
fi
echo

# --- Summary ---
echo "== Summary =="

if ((${#ok_pkgs[@]})); then
  ok "Installed packages: ${ok_pkgs[*]}"
fi
if ((${#missing_pkgs[@]})); then
  err "Missing packages: ${missing_pkgs[*]}"
fi

if ((${#ok_bins[@]})); then
  ok "Binaries present: ${ok_bins[*]}"
fi
if ((${#missing_bins[@]})); then
  warn "Missing binaries: ${missing_bins[*]}"
fi

if ((${#services_running[@]})); then
  ok "Running services: ${services_running[*]}"
fi
if ((${#services_stopped[@]})); then
  err "Stopped services: ${services_stopped[*]}"
fi
if ((${#services_notfound[@]})); then
  warn "Not installed services: ${services_notfound[*]}"
fi

# exit code
rc=0
if ((${#missing_pkgs[@]})) || ((${#services_stopped[@]})); then
  rc=1
fi
exit "$rc"
