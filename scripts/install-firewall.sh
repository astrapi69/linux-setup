#!/usr/bin/env bash
# scripts/install-firewall.sh
# Installs UFW and Fail2ban, sets UFW's default policies (deny incoming,
# allow outgoing), allows 22/tcp and enables both. The Fail2ban jail of
# linux-setup is harden's (provision-security.sh), installed as
# /etc/fail2ban/jail.d/linux-setup.local; this installer installs no jail
# file of its own beside it.

set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
source "$DIR/common.sh"

log "Installing UFW and Fail2ban..."

pm_install ufw fail2ban

# Configure UFW. ufw writes its own files (UFW_FILES, common.sh): each that
# is there is backed up before the first ufw call, and the backups of the
# files the calls left as they were are dropped after the last, as harden
# and the fix firewall.disabled do. As root or as a user who calls sudo.
log "Configuring UFW firewall..."
backup_config_ufw_files
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 22/tcp comment 'Allow SSH' || true
sudo ufw --force enable
backup_drop_unchanged_ufw_files

# Enable Fail2ban
log "Enabling Fail2ban..."
sudo systemctl enable --now fail2ban 2>/dev/null || true

log "✅ Firewall (UFW) and Fail2ban installed and configured."