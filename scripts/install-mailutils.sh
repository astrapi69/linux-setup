#!/usr/bin/env bash
# scripts/install-mailutils.sh
# Installs the mail command: mailutils with apt, s-nail with pacman.
# linux-setup sends no report by mail. etc/cron.daily/chkrootkit.sh, which
# linux-setup does not install, mails the chkrootkit output with it when
# CHKROOTKIT_MAIL_TO is set in /etc/linux-setup/security.env.

set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
source "$DIR/common.sh"

log "Installing the mail command..."

case "$(pm)" in
  pacman)
    # On Arch/Manjaro, 'mail' is provided by 's-nail'
    pm_install s-nail
    log "✅ Installed s-nail (provides 'mail' command)."
    ;;
  apt)
    # On Debian/Ubuntu, install 'mailutils'
    pm_install mailutils
    log "✅ Installed mailutils."
    ;;
  *)
    log "Unsupported package manager: $(pm)"
    exit 1
    ;;
esac