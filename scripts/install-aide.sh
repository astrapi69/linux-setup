#!/usr/bin/env bash
set -euo pipefail

# install-aide.sh — install AIDE file integrity monitoring (issue #75).
# Installs the package, the tuned config, the weekly check timer, and
# initializes the baseline database if none exists.
#
# Usage:
#   install-aide.sh               install everything, baseline if missing
#   install-aide.sh --no-baseline install everything, take no baseline
#   install-aide.sh --renew       accept the current state of the filesystem
#                                 as the new baseline (installs nothing)
#
# provision-security.sh harden calls it twice: --no-baseline in the middle
# of the run, --renew at its end, after the last step that writes below the
# watched trees (/etc, /usr, ...), when the run changed something there or
# there is no baseline yet. Run --renew by hand after package updates you
# have looked at: sudo bash scripts/install-aide.sh --renew (it always
# renews; started without root, it starts itself again through sudo).
# LS_AIDE_DB, LS_AIDE_CONF, LS_AIDE_SYSTEM_REPORT,
# LS_AIDE_PRE_RENEW_REPORT and LS_AIDE_LOCK override the paths (test
# seams).

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=./common.sh
source "${SCRIPT_DIR}/common.sh"

MODE=install
case "${1:-}" in
  "") ;;
  --no-baseline) MODE=no-baseline ;;
  --renew) MODE=renew ;;
  *)
    echo "usage: install-aide.sh [--no-baseline | --renew]" >&2
    exit 2
    ;;
esac

AIDE_CONF="${LS_AIDE_CONF:-/etc/aide/aide.conf}"
AIDE_DB="${LS_AIDE_DB:-/var/lib/aide/aide.db}"
REPORT_DIR_DEFAULT="/var/lib/linux-setup/reports"
ACTIVE_REPORT="${LS_AIDE_SYSTEM_REPORT:-${REPORT_DIR_DEFAULT}/aide_report.json}"
PRE_RENEW_REPORT="${LS_AIDE_PRE_RENEW_REPORT:-${REPORT_DIR_DEFAULT}/aide_pre_renew_report.json}"

init_baseline() {
  log "Initializing AIDE baseline database (this can take a while)"
  if sudo aide --config "$AIDE_CONF" --init; then
    if [[ -f "${AIDE_DB}.new" ]]; then
      sudo mv "${AIDE_DB}.new" "$AIDE_DB"
    fi
    log "✅ AIDE baseline initialized: $AIDE_DB"
  else
    warn "AIDE initialization failed; run 'sudo aide --init' manually"
  fi
}

# Accept the filesystem as it is now. "aide --update" reports against the
# old database and writes the new one in the same scan (aide(1): "Checks the
# database and updates the database non-interactively"; the new database goes
# to database_out, here aide.db.new, and the input and output must differ).
# check-aide.sh --update turns that report into the findings of the weekly
# check and keeps them in PRE_RENEW_REPORT, so the renewal never swallows a
# change unseen. Then the new database replaces the active one, as
# init_baseline does (Debian's README.Debian, "Copying (activating) the new
# database", does the same cp by hand).
renew_baseline() {
  if ! command -v aide >/dev/null 2>&1; then
    err "aide not found; install it with scripts/install-aide.sh"
    return 1
  fi
  if [[ ! -f "$AIDE_DB" ]]; then
    init_baseline
    return 0
  fi
  log "Renewing the AIDE baseline (this can take a while)"
  sudo rm -f -- "${AIDE_DB}.new"
  # check-aide.sh creates the report directory, exits 1 when it found
  # differences; that is its report, not a failure. Whether aide worked is
  # told by the new database below.
  sudo bash "${SCRIPT_DIR}/check-aide.sh" --update --json-out "$PRE_RENEW_REPORT" || true
  if [[ ! -f "${AIDE_DB}.new" ]]; then
    err "AIDE renewal failed: no new database was written; the old baseline stays"
    return 1
  fi
  sudo mv "${AIDE_DB}.new" "$AIDE_DB"
  log "What the check found against the old baseline: $PRE_RENEW_REPORT"
  # The accepted changes are in the baseline now: the report that verify
  # reads must not claim them any longer. The weekly check replaces it.
  local empty
  empty="$(mktemp)"
  printf '%s\n' '{"source": "aide", "findings": []}' > "$empty"
  sudo install -D -m 0644 -o root -g root "$empty" "$ACTIVE_REPORT"
  rm -f -- "$empty"
  log "AIDE baseline renewed: $AIDE_DB"
}

# take_aide_lock: hold AIDE_LOCK (common.sh) until this script ends, so that
# no AIDE check (check-aide.sh) runs while the baseline is renewed: a check
# then would compare the files with the baseline that is being replaced,
# and its report could follow the renewal's empty one. A check that runs
# when the renewal starts is waited for, at most LS_AIDE_LOCK_WAIT seconds
# (default 3600); the renewal then fails and the old baseline stays.
AIDE_LOCK_WAIT="${LS_AIDE_LOCK_WAIT:-3600}"
[[ "$AIDE_LOCK_WAIT" =~ ^[0-9]+$ ]] || AIDE_LOCK_WAIT=3600
take_aide_lock() {
  if ! command -v flock >/dev/null 2>&1; then
    warn "flock (util-linux) not found: the renewal runs without the lock that keeps an AIDE check out"
    return 0
  fi
  exec 9>"$AIDE_LOCK"
  if flock -n 9; then
    return 0
  fi
  log "An AIDE check runs right now; the renewal waits for it to end (at most $AIDE_LOCK_WAIT seconds)"
  if ! flock -w "$AIDE_LOCK_WAIT" 9; then
    err "AIDE renewal not done: the AIDE check did not end within $AIDE_LOCK_WAIT seconds; the old baseline stays"
    return 1
  fi
}

if [[ "$MODE" == "renew" ]]; then
  # The lock lies below /run, where only root writes.
  if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
    exec sudo bash "${BASH_SOURCE[0]}" --renew
  fi
  take_aide_lock
  renew_baseline
  exit 0
fi

log "Installing AIDE..."
case "$(pm_detect)" in
  apt)
    # apt-get update only when the package lists are not fresh, by the rule
    # harden follows (apt_lists_fresh in common.sh, issue #151). When the
    # install fails with lists that were not updated, they are updated and
    # the install is tried once more.
    if apt_lists_fresh; then
      if ! sudo apt-get install -y aide aide-common; then
        warn "apt-get install failed with package lists that were not updated; running apt-get update and installing again"
        sudo apt-get update
        sudo apt-get install -y aide aide-common
      fi
    else
      sudo apt-get update
      sudo apt-get install -y aide aide-common
    fi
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
  # The distribution's file is a conffile; keep its content (or the user's
  # edits) as a backup unless the tuned file is already in place (issue #70).
  backup_config_if_changed "$AIDE_CONF" "${REPO_ROOT}/security/config/aide.conf"
  # Written only when it differs, so a repeated run leaves it untouched.
  install_root_file 0644 "${REPO_ROOT}/security/config/aide.conf" "$AIDE_CONF"
  # AIDE 0.19 removed the 'database' directive; validate before use (#140).
  if command -v aide >/dev/null 2>&1; then
    sudo aide --config-check --config "$AIDE_CONF" || warn "aide config validation failed"
  fi
fi

# Initialize the baseline database if missing (harden passes --no-baseline
# and takes it at its end, see the header).
if [[ "$MODE" == "install" ]] && command -v aide >/dev/null 2>&1 && [[ ! -f "$AIDE_DB" ]]; then
  init_baseline
fi

# Weekly check timer (issue #75): install check-aide.sh root-owned (#63
# pattern) and enable the canonical weekly unit from security/systemd/.
LS_LIB="/usr/local/lib/linux-setup/scripts"
install_root_dir 0755 "$LS_LIB"
# Started from the installed tree (a harden through the daemon), the script
# is already where it belongs; install refuses a source that is its own
# destination. A script and units that are already as installed are left
# untouched (install_root_file).
if [[ ! "${SCRIPT_DIR}/check-aide.sh" -ef "$LS_LIB/check-aide.sh" ]]; then
  install_root_file 0755 "${SCRIPT_DIR}/check-aide.sh" "$LS_LIB/check-aide.sh"
fi
install_root_file 0644 "${REPO_ROOT}/security/systemd/aide-check.service" /etc/systemd/system/aide-check.service
install_root_file 0644 "${REPO_ROOT}/security/systemd/aide-check.timer" /etc/systemd/system/aide-check.timer
sudo systemctl daemon-reload
sudo systemctl enable --now aide-check.timer
log "✅ Weekly AIDE check timer enabled (Sun 04:00)"
