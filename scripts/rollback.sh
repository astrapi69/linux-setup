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
# time stamp. Anything else is refused before a file is copied: one line on
# stderr says why, and the exit code is 2.
#
# Restoring an sshd_config validates with sshd -t and reverts on failure;
# after a successful sshd_config restore the service is reloaded.
# LS_BACKUP_DIR overrides the backup location, LS_RESTORE_ROOT stands in
# for / in front of each listed file (test seams).
#
# A copied file does nothing until the program that reads it is told, so a
# restore also applies it, chosen by the target path: the sysctl drop-in
# (sysctl --system), the fail2ban jail (fail2ban-client reload) and the
# audit rules (augenrules --load). A failed apply step makes the restore
# exit non-zero and leaves the restored file in place. Any other listed file
# is only copied.

# shellcheck source=./common.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"

BACKUP_DIR="${LS_BACKUP_DIR:-/var/backups/linux-setup}"

usage() {
  sed -n '3,20p' "$0" >&2
  exit 2
}

# refuse <reason>: end a restore that does not meet the contract, before
# anything is copied. %q keeps a newline in an argument from starting a
# second line.
refuse() {
  printf 'Restore refused: %s (backup %q, target %q)\n' "$1" "$BACKUP" "$TARGET" >&2
  exit 2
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
    # backup_config names a backup <file name>_<YYYY-MM-DD>_<HHMMSS>.
    # [[:digit:]] is 0 to 9 in every locale, unlike a range; the pattern is
    # left unquoted after =~ so that it is read as a regular expression.
    STAMP="${BACKUP#"${OWN_FILE##*/}_"}"
    STAMP_RE='^[[:digit:]]{4}-[[:digit:]]{2}-[[:digit:]]{2}_[[:digit:]]{6}$'
    [[ "$STAMP" != "$BACKUP" && $STAMP =~ $STAMP_RE ]] \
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
        if ! sshd -t; then
          echo "sshd -t validation failed; reverting restore" >&2
          if [[ -n "$PREV" ]]; then
            cp -a -- "$PREV" "$TARGET"
          fi
          [[ -n "$PREV" ]] && rm -f -- "$PREV"
          exit 1
        fi
        systemctl reload sshd
        ;;
    esac
    [[ -n "$PREV" ]] && rm -f -- "$PREV"
    echo "Restored $BACKUP_FILE -> $TARGET"
    APPLY=()
    case "$TARGET" in
      */sysctl.d/99-linux-setup.conf) APPLY=(sysctl --system) ;;
      */fail2ban/jail.d/linux-setup.local) APPLY=(fail2ban-client reload) ;;
      */audit/rules.d/linux-setup.rules) APPLY=(augenrules --load) ;;
    esac
    if ((${#APPLY[@]} > 0)); then
      if "${APPLY[@]}"; then
        echo "Applied: ${APPLY[*]}"
      else
        echo "${APPLY[*]} failed: the restored file $TARGET is left in place but is not applied" >&2
        exit 1
      fi
    fi
    ;;
  *)
    usage
    ;;
esac
