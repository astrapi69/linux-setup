#!/usr/bin/env bash
# scripts/install-security.sh
# Master script to install the full security stack.

set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
source "$DIR/common.sh"

log "🚀 Starting installation of the Security Stack..."

# Step 0: Ensure jq is available (required for JSON reports)
if ! command -v jq >/dev/null 2>&1; then
    log "ℹ️  jq not found. Installing jq (required for JSON reports)..."
    "$DIR/install-jq.sh"
else
    log "✅ jq already installed ($(jq --version))"
fi

# Step 1: Install core security tools. Run with bash, as harden runs its
# installers: git keeps install-falco.sh and install-firewall.sh without
# the execute bit, so started as programs they fail with "Permission denied".
bash "$DIR/install-lynis.sh"
bash "$DIR/install-auditd.sh"
bash "$DIR/install-falco.sh"
bash "$DIR/install-firewall.sh"

# Step 2: Install additional helper tools
log "Installing helper tools (rkhunter, chkrootkit, btop, ...)..."
pm_install rkhunter chkrootkit lsof net-tools btop glances nethogs

# Step 3: Install and enable the automated security report timer
log "Setting up automated security reporting..."

# Copy the verify scripts to the root-owned location the canonical unit
# executes (issues #63, #69), plus the systemd units
sudo install -d -m 0755 /usr/local/lib/linux-setup/scripts
sudo install -m 0755 "$DIR/verify-security.sh" /usr/local/lib/linux-setup/scripts/verify-security.sh
sudo install -m 0755 "$DIR/verify-security-json.sh" /usr/local/lib/linux-setup/scripts/verify-security-json.sh
sudo install -m 0644 "$DIR/common.sh" /usr/local/lib/linux-setup/scripts/common.sh
sudo install -m 0644 "$DIR/../security/systemd/security-check.service" /etc/systemd/system/
sudo install -m 0644 "$DIR/../security/systemd/security-check.timer"   /etc/systemd/system/

# Install logrotate configuration
sudo install -m 0644 "$DIR/../etc/logrotate.d/linux-setup" /etc/logrotate.d/linux-setup 2>/dev/null || log "ℹ️  Logrotate config not found (optional)."

# What the service needs to start: its EnvironmentFile= (named without "-",
# so a missing file fails the start, systemd.exec(5)) and the directory its
# ExecStart appends the dated log to. Both as harden makes them. An existing
# file is kept as it is: harden records the profile it applied there
# (LS_PROFILE, read by the daily check), and this installer applies none.
sudo install -d -m 0750 -o root -g adm /var/log/linux-setup
if [[ -e /etc/default/linux-setup ]]; then
    log "Keeping /etc/default/linux-setup as it is"
else
    log "Writing /etc/default/linux-setup"
    write_defaults_file "$(cd "$DIR/.." && pwd)" /var/log/linux-setup
fi

# Reload systemd and enable the timer
sudo systemctl daemon-reload
sudo systemctl enable --now security-check.timer

log "✅ Security Stack installation completed."
log "📅 First automated report scheduled for: $(sudo systemctl list-timers security-check.timer --no-pager | tail -n +2 | awk '{print $2}')"
log "🧪 Manual test: sudo bash /usr/local/lib/linux-setup/scripts/verify-security.sh"

# Optional: Install mailutils for email reports. Only a terminal can answer:
# read returns non-zero at end of file (bash(1)), which would end this
# script under set -e after everything above is installed.
if [[ -t 0 ]]; then
    read -p "Install mailutils for email reports? (y/N): " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        bash "$DIR/install-mailutils.sh"
        echo "ℹ️  Don't forget to configure EMAIL in /etc/linux-setup/security.env"
    fi
else
    log "Skipped the question about mailutils for email reports: standard input is not a terminal. Install it later with scripts/install-mailutils.sh."
fi
