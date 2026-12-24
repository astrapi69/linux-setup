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

# /etc/default/linux-setup, written the same way as by harden (common.sh)
# shellcheck source=./common.sh
source "$SCRIPT_DIR/common.sh"
write_defaults_file "$LS_REPO" "$LOG_DIR"

install -D -m 0644 "$REPO_ROOT/security/systemd/security-check.service" /etc/systemd/system/security-check.service
install -D -m 0644 "$REPO_ROOT/security/systemd/security-check.timer"   /etc/systemd/system/security-check.timer
install -D -m 0644 -o root -g root "$REPO_ROOT/etc/logrotate.d/linux-setup" /etc/logrotate.d/linux-setup

# Canonical timer design (issue #69): install the verify scripts to the
# root-owned location the unit executes (#63).
install -d -m 0755 -o root -g root /usr/local/lib/linux-setup/scripts
install -m 0755 -o root -g root "$REPO_ROOT/scripts/verify-security.sh" /usr/local/lib/linux-setup/scripts/verify-security.sh
install -m 0755 -o root -g root "$REPO_ROOT/scripts/verify-security-json.sh" /usr/local/lib/linux-setup/scripts/verify-security-json.sh
install -m 0644 -o root -g root "$REPO_ROOT/scripts/common.sh" /usr/local/lib/linux-setup/scripts/common.sh

# /etc/linux-setup/security.env (issue #10 / C6): the settings that
# etc/cron.daily/chkrootkit.sh reads (CHKROOTKIT_MAIL_TO). The daily check
# reads nothing from it. A file that is there is replaced.
install -d -m 0755 /etc/linux-setup
install -D -m 0644 "$REPO_ROOT/security/config/security.env" /etc/linux-setup/security.env

systemctl daemon-reload
systemctl enable --now security-check.timer
systemctl start security-check.service || true

echo "== status =="
systemctl status --no-pager security-check.service | sed -n '1,25p' || true

echo "== last log =="
LAST_LOG=$(ls -1t "$LOG_DIR"/security_check_*.log 2>/dev/null | head -n1 || true)
[[ -n "$LAST_LOG" ]] && tail -n 100 "$LAST_LOG" || echo "No log yet."
