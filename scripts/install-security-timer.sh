#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

LS_REPO="${LS_REPO:-$REPO_ROOT}"
LOG_DIR="${LOG_DIR:-/var/log/linux-setup}"

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  echo "Run as root: sudo env LS_REPO=\"$LS_REPO\" LOG_DIR=\"$LOG_DIR\" bash $0"; exit 1
fi

install -d -m 0750 -o root -g adm "$LOG_DIR"

# /etc/default/linux-setup, written the same way as by harden (common.sh).
# This installer applies no profile and keeps the one a harden run recorded
# there: verify-security-json.sh reads LS_PROFILE to decide whether Falco
# is expected, and without it the daily check expects the full stack. The
# line is read as verify-security-json.sh reads it, and only a profile name
# is written again. LS_REPO and LOG_DIR are this run's.
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"
RECORDED_PROFILE=""
if [[ -r /etc/default/linux-setup ]]; then
  RECORDED_PROFILE="$(sed -n 's/^LS_PROFILE="\{0,1\}\([A-Za-z0-9_-]*\)"\{0,1\}$/\1/p' /etc/default/linux-setup | tail -n 1)"
fi
is_profile_name "$RECORDED_PROFILE" || RECORDED_PROFILE=""
write_defaults_file "$LS_REPO" "$LOG_DIR" "$RECORDED_PROFILE"

# Units, logrotate entry and scripts as harden installs them: each is
# written only when it differs (install_root_file, common.sh).
install_root_file 0644 "$REPO_ROOT/security/systemd/security-check.service" /etc/systemd/system/security-check.service
install_root_file 0644 "$REPO_ROOT/security/systemd/security-check.timer" /etc/systemd/system/security-check.timer
install_root_file 0644 "$REPO_ROOT/etc/logrotate.d/linux-setup" /etc/logrotate.d/linux-setup

# Canonical timer design (issue #69): install the verify scripts to the
# root-owned location the unit executes (#63).
install_root_dir 0755 /usr/local/lib/linux-setup/scripts
install_root_file 0755 "$REPO_ROOT/scripts/verify-security.sh" /usr/local/lib/linux-setup/scripts/verify-security.sh
install_root_file 0755 "$REPO_ROOT/scripts/verify-security-json.sh" /usr/local/lib/linux-setup/scripts/verify-security-json.sh
install_root_file 0644 "$REPO_ROOT/scripts/common.sh" /usr/local/lib/linux-setup/scripts/common.sh

# /etc/linux-setup/security.env (issue #10 / C6): the settings that
# etc/cron.daily/chkrootkit.sh reads (CHKROOTKIT_MAIL_TO). The daily check
# reads nothing from it. It is installed only where there is none: harden
# and the GUI's Mail recipient write CHKROOTKIT_MAIL_TO into it
# (set_mail_recipient, apply_system_setting), and an administrator may have
# set more there. A file that is there stays as it is.
install -d -m 0755 /etc/linux-setup
if [[ ! -e /etc/linux-setup/security.env ]]; then
  install -D -m 0644 "$REPO_ROOT/security/config/security.env" /etc/linux-setup/security.env
fi

systemctl daemon-reload
systemctl enable --now security-check.timer
systemctl start security-check.service || true

echo "== status =="
systemctl status --no-pager security-check.service | sed -n '1,25p' || true

echo "== last log =="
LAST_LOG=$(ls -1t "$LOG_DIR"/security_check_*.log 2>/dev/null | head -n1 || true)
[[ -n "$LAST_LOG" ]] && tail -n 100 "$LAST_LOG" || echo "No log yet."
