#!/usr/bin/env bash
set -euo pipefail

# rollback.sh — list and restore config backups (issue #70).
# Backups are created by backup_config (common.sh) before config changes.
#
# Usage:
#   bash scripts/rollback.sh --list
#   bash scripts/rollback.sh --restore <backup-name> <target-path>
#
# A restore copies a backup back onto the file it was taken from, and
# nothing else. <backup-name> is a name as --list prints it: a regular file
# directly in the backup directory, not a link. <target-path> is one of the
# files linux-setup backs up (BACKED_UP_FILES in common.sh), not a link, and
# the backup is one of that file: its name is the file's name, "_" and the
# time stamp, which ends in ".1", ".2" ... for the second and later backup
# of one second. Anything else is refused before a file is copied: one
# line on stderr says why, and the exit code is 2.
#
# Restoring an sshd_config validates with sshd -t and reverts on failure
# (the directory /run/sshd that sshd -t needs is created first when it is
# missing, as harden does); after a successful sshd_config restore the SSH
# unit the host has (ssh.service or sshd.service) is reloaded where it
# runs, and a reload that fails makes the restore exit 1 with the restored
# file in place. LS_BACKUP_DIR overrides the backup location,
# LS_RESTORE_ROOT stands in for / in front of each listed file,
# LS_SSHD_RUNTIME_DIR for /run/sshd (test seams).
#
# A copied file does nothing until the program that reads it is told, so a
# restore also applies it, chosen by the target path: the sysctl drop-in
# (sysctl --system), the fail2ban jail (fail2ban-client reload), the audit
# rules (augenrules --load) and the timer override (systemctl daemon-reload,
# then systemctl try-restart security-check.timer, as a change of the
# setting does). A failed apply step makes the restore exit non-zero and
# leaves the restored file in place. Any other listed file is only copied:
# 20auto-upgrades and security.env are read anew by apt and the chkrootkit
# job at their next run. A restore never writes the system settings
# (/etc/linux-setup/settings.json); the Rollback & Recovery page says
# which of the two a later harden or change of the setting applies.

# shellcheck source=./common.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"

BACKUP_DIR="${LS_BACKUP_DIR:-/var/backups/linux-setup}"

usage() {
  sed -n '3,18p' "$0" >&2
  exit 2
}

# refuse <reason>: end a restore that does not meet the contract, before
# anything is copied. %q keeps a newline in an argument from starting a
# second line.
refuse() {
  printf 'Restore refused: %s (backup %q, target %q)\n' "$1" "$BACKUP" "$TARGET" >&2
  exit 2
}

# apply <command>...: tell the program that reads the restored file. A
# failure ends the restore with 1 and leaves the restored file in place.
apply() {
  if "$@"; then
    echo "Applied: $*"
  else
    echo "$* failed: the restored file $TARGET is left in place but is not applied" >&2
    exit 1
  fi
}

# listed_file <target-path>: print the entry of BACKED_UP_FILES that the
# path names, exactly as written; fail when it names none.
listed_file() {
  local file
  for file in "${BACKED_UP_FILES[@]}"; do
    if [[ "$1" == "${LS_RESTORE_ROOT:-}$file" ]]; then
      printf '%s\n' "$file"
      return 0
    fi
  done
  return 1
}

case "${1:-}" in
  --list)
    if [[ ! -d "$BACKUP_DIR" ]]; then
      echo "No backups yet ($BACKUP_DIR does not exist)."
      exit 0
    fi
    ls -1 "$BACKUP_DIR"
    ;;
  --restore)
    [[ $# -eq 3 ]] || usage
    BACKUP="$2"
    TARGET="$3"
    case "$BACKUP" in
      "" | . | .. | -* | */*)
        refuse "a backup is given by its name as --list prints it"
        ;;
    esac
    OWN_FILE="$(listed_file "$TARGET")" \
      || refuse "the target is not one of the files linux-setup backs up"
    # The name binds the backup to the file it was taken of (is_backup_of,
    # common.sh): <file name>_<YYYY-MM-DD>_<HHMMSS>, or with ".1", ".2" ...
    # after the stamp for the second and later backup of one second.
    is_backup_of "$BACKUP" "$OWN_FILE" \
      || refuse "the backup was not taken of $OWN_FILE"
    [[ ! -L "$TARGET" ]] || refuse "the target is a link"
    [[ ! -e "$TARGET" || -f "$TARGET" ]] || refuse "the target is not a regular file"
    BACKUP_FILE="$BACKUP_DIR/$BACKUP"
    [[ ! -L "$BACKUP_FILE" ]] || refuse "the backup is a link"
    [[ -f "$BACKUP_FILE" ]] || refuse "no such backup in $BACKUP_DIR"
    # Keep the current state so a failed validation can be reverted.
    PREV=""
    if [[ -f "$TARGET" ]]; then
      PREV="$(mktemp)"
      cp -a -- "$TARGET" "$PREV"
    fi
    cp -a -- "$BACKUP_FILE" "$TARGET"
    case "$TARGET" in
      *sshd_config*)
        # sshd -t accepts a configuration only when its privilege separation
        # directory exists, which the SSH service creates when it starts
        # (ensure_sshd_runtime_dir, common.sh): created first, so that the
        # test judges the restored file.
        ensure_sshd_runtime_dir
        if ! sshd -t; then
          echo "sshd -t validation failed; reverting restore" >&2
          if [[ -n "$PREV" ]]; then
            cp -a -- "$PREV" "$TARGET"
          fi
          [[ -n "$PREV" ]] && rm -f -- "$PREV"
          exit 1
        fi
        # The SSH unit the host has (reload_ssh_unit, common.sh); a reload
        # that fails ends the restore as a failed apply step does.
        if ! reload_ssh_unit; then
          [[ -n "$PREV" ]] && rm -f -- "$PREV"
          echo "The SSH unit could not be reloaded: the restored file $TARGET is left in place but is not applied" >&2
          exit 1
        fi
        ;;
    esac
    [[ -n "$PREV" ]] && rm -f -- "$PREV"
    echo "Restored $BACKUP_FILE -> $TARGET"
    case "$TARGET" in
      */sysctl.d/99-linux-setup.conf) apply sysctl --system ;;
      */fail2ban/jail.d/linux-setup.local) apply fail2ban-client reload ;;
      */audit/rules.d/linux-setup.rules) apply augenrules --load ;;
      */security-check.timer.d/override.conf)
        apply systemctl daemon-reload
        apply systemctl try-restart security-check.timer
        ;;
    esac
    ;;
  *)
    usage
    ;;
esac
