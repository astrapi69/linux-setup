#!/usr/bin/env bash
set -euo pipefail

# rollback.sh — list and restore config backups (issue #70).
# Backups are created by backup_config (common.sh) before config changes.
#
# Usage:
#   bash scripts/rollback.sh --list
#   bash scripts/rollback.sh --restore <backup-file> <target-path>
#
# Restoring an sshd_config validates with sshd -t and reverts on failure;
# after a successful sshd_config restore the service is reloaded.
# LS_BACKUP_DIR overrides the backup location (test seam).

BACKUP_DIR="${LS_BACKUP_DIR:-/var/backups/linux-setup}"

usage() {
  sed -n '3,12p' "$0" >&2
  exit 2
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
    if [[ ! -f "$BACKUP" ]]; then
      echo "Backup not found: $BACKUP" >&2
      exit 2
    fi
    # Keep the current state so a failed validation can be reverted.
    PREV=""
    if [[ -f "$TARGET" ]]; then
      PREV="$(mktemp)"
      cp -a -- "$TARGET" "$PREV"
    fi
    cp -a -- "$BACKUP" "$TARGET"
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
    echo "Restored $BACKUP -> $TARGET"
    ;;
  *)
    usage
    ;;
esac
