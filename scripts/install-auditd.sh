#!/usr/bin/env bash
# scripts/install-auditd.sh
# Installs and enables auditd for system auditing.

set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
source "$DIR/common.sh"

log "Installing auditd..."

case "$(pm)" in
    pacman)
        pm_install audit
        ;;
    apt)
        pm_install auditd audispd-plugins
        ;;
    *)
        log "Unsupported package manager for auditd installation."
        exit 1
        ;;
esac

# Enable and start the service
sudo systemctl enable --now auditd 2>/dev/null || true

# Copy custom rules if they exist
if [ -f "$DIR/../security/config/audit.rules" ]; then
    sudo mkdir -p /etc/audit/rules.d
    # Same name as provision-security.sh harden. Every file ending in .rules is
    # merged by augenrules (augenrules(8)), so two names would load the rules twice.
    # Backed up and installed as harden does it: a backup only when the
    # content changes (issue #70), and install -C leaves a file whose
    # content, mode and owner are already right untouched (install(1),
    # --compare), so a run that changes nothing adds no backup.
    backup_config_if_changed /etc/audit/rules.d/linux-setup.rules "$DIR/../security/config/audit.rules"
    sudo install -C -D -m 0640 -o root -g root "$DIR/../security/config/audit.rules" /etc/audit/rules.d/linux-setup.rules
    if [ -f /etc/audit/rules.d/99-linux-setup.rules ]; then
        sudo rm -f /etc/audit/rules.d/99-linux-setup.rules
        log "Removed /etc/audit/rules.d/99-linux-setup.rules, an older version of this script wrote it."
    fi
    # Restarting the daemon is refused on Debian/Ubuntu (RefuseManualStop);
    # load rules with augenrules instead (issue #10 / C2).
    sudo augenrules --load || warn "augenrules --load failed; audit rules may not be active"
    log "✅ Custom audit rules deployed."
fi

log "✅ auditd installed and enabled."