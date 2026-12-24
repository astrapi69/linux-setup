#!/bin/sh
# chkrootkit daily cron scan
# Configuration: /etc/linux-setup/security.env (overridable via CHKROOTKIT_CONFIG)
#   CHKROOTKIT_MAIL_TO      – recipient address (empty / unset = no mail sent)
#   CHKROOTKIT_MAIL_SUBJECT – mail subject (default: Report of chkrootkit from <host>)

CONFIG_FILE="${CHKROOTKIT_CONFIG:-/etc/linux-setup/security.env}"
if [ -f "$CONFIG_FILE" ]; then
    . "$CONFIG_FILE"
fi

MAIL_TO="${CHKROOTKIT_MAIL_TO:-}"
MAIL_SUBJECT="${CHKROOTKIT_MAIL_SUBJECT:-Report of chkrootkit from $(hostname)}"

# Send scan results only when a recipient is configured; otherwise scan silently.
# The test names the program the pipe calls: cron runs this script with the
# PATH of its crontab, where a "mail" found by name need not be /usr/bin/mail.
# Bounded: the chkdirs hidden-directories check can block indefinitely (#147).
if [ -n "$MAIL_TO" ] && [ -x /usr/bin/mail ]; then
    timeout 1800 /usr/sbin/chkrootkit 2>&1 | /usr/bin/mail -s "$MAIL_SUBJECT" "$MAIL_TO"
else
    timeout 1800 /usr/sbin/chkrootkit >/dev/null 2>&1 || true
fi
