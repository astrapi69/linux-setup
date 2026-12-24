#!/usr/bin/env bats
# #70, Phase 3 exit criterion "a bad change can be undone". The commands
# as docs/wiki/Rollback-&-Recovery.md writes them:
#   sudo bash scripts/rollback.sh --list
#   sudo bash scripts/rollback.sh --restore <backup> <file>
# AC-3.1: a backup for each file of the table "What is backed up" that
#   existed before the first harden and that the first harden changed,
#   with the content it had before (04_harden.bats kept a copy of each;
#   the state after the first harden is the snapshot 05_repeat_harden.bats
#   took before the second). The files a package brought during harden and
#   the installers replaced (aide.conf, the Falco local rules) have a
#   backup as well.
# AC-3.2: the restore of one of them gives the file back as it was before
#   harden.
# AC-3.3: the restore onto a file that is not in the table is refused:
#   exit 2, one line on stderr, nothing copied.

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  # The limit of each case in seconds (bats 1.8.0 and later).
  export BATS_TEST_TIMEOUT=900
}

setup() {
  load helpers
  acceptance_guard
  acc_init
}

# changed_by_first_harden: the documented files that existed before the
# first harden and whose content it changed, one per line.
changed_by_first_harden() {
  local f copy sum
  while IFS= read -r f; do
    copy="$ACC_DIR/state/preharden/${f//\//_}"
    [ -f "$copy" ] || continue
    sum="$(awk -v f="$f" '$2 == f { print $1 }' "$ACC_DIR/state/harden-2-before.sha256")"
    if [ "$sum" != "$(sha256sum < "$copy" | awk '{ print $1 }')" ]; then
      printf '%s\n' "$f"
    fi
  done < "$ACC_DIR/state/documented-backup-files"
}

# first_backup_of <file>: the oldest backup of the file, by its name
# (<name>_<date>_<time>, with a counter .<n> when two backups of one file
# fall into the same second).
first_backup_of() {
  grep -E "^$(basename "$1" | sed 's/\./\\./g')_[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}(\.[0-9]+)?$" "$ACC_DIR/state/rollback-list" \
    | sort | head -n 1
}

@test "AC-3.1: rollback --list shows a backup of each file harden changed, with its content from before harden" {
  local f b bad=0 changed=()
  (cd "$REPO_ROOT" && sudo bash scripts/rollback.sh --list) > "$ACC_DIR/state/rollback-list"
  cat "$ACC_DIR/state/rollback-list"
  mapfile -t changed < <(changed_by_first_harden)
  acc_note "- files of the backup table that the first harden changed: ${changed[*]:-none}"
  [ "${#changed[@]}" -gt 0 ]
  for f in "${changed[@]}"; do
    b="$(first_backup_of "$f")"
    if [ -z "$b" ]; then
      echo "no backup of $f" >&2
      bad=$((bad + 1))
    elif ! sudo cmp -s -- "/var/backups/linux-setup/$b" "$ACC_DIR/state/preharden/${f//\//_}"; then
      echo "the backup $b is not the content of $f before harden" >&2
      bad=$((bad + 1))
    fi
  done
  for f in /etc/aide/aide.conf /etc/falco/falco_rules.local.yaml; do
    if [ ! -f "$ACC_DIR/state/preharden/${f//\//_}" ] && [ -z "$(first_backup_of "$f")" ]; then
      echo "no backup of $f, which a package brought and an installer replaced" >&2
      bad=$((bad + 1))
    fi
  done
  [ "$bad" -eq 0 ]
}

@test "AC-3.2: the restore of a backup gives the file back as it was before harden" {
  local f b target="" rc=0
  for f in /etc/ufw/sysctl.conf /etc/default/ufw /etc/ufw/ufw.conf /etc/ufw/user.rules /etc/ufw/user6.rules /etc/apt/apt.conf.d/20auto-upgrades; do
    if grep -qxF -- "$f" < <(changed_by_first_harden) && [ -n "$(first_backup_of "$f")" ]; then
      target="$f"
      break
    fi
  done
  echo "restoring: ${target:-none}"
  [ -n "$target" ]
  b="$(first_backup_of "$target")"
  (cd "$REPO_ROOT" && sudo timeout --kill-after=60 "$ACC_LIMIT_SHORT" bash scripts/rollback.sh --restore "$b" "$target") \
    > "$ACC_DIR/logs/restore-$b.log" 2>&1 || rc=$?
  cat "$ACC_DIR/logs/restore-$b.log"
  acc_note "- restore of $b onto $target: exit $rc"
  [ "$rc" -eq 0 ]
  sudo cmp -- "$target" "$ACC_DIR/state/preharden/${target//\//_}"
}

@test "AC-3.3: a restore onto a file that is not in the table is refused: exit 2, one line on stderr, nothing copied" {
  local b rc=0
  b="$(sort "$ACC_DIR/state/rollback-list" | head -n 1)"
  [ -n "$b" ]
  acc_config_snapshot "$ACC_DIR/state/refused-before.sha256"
  (cd "$REPO_ROOT" && sudo timeout --kill-after=60 "$ACC_LIMIT_SHORT" bash scripts/rollback.sh --restore "$b" /etc/hostname) \
    > "$ACC_DIR/state/refused.out" 2> "$ACC_DIR/state/refused.err" || rc=$?
  cat "$ACC_DIR/state/refused.out" "$ACC_DIR/state/refused.err"
  acc_note "- restore onto /etc/hostname: exit $rc, stderr: $(cat "$ACC_DIR/state/refused.err")"
  [ "$rc" -eq 2 ]
  [ "$(wc -l < "$ACC_DIR/state/refused.err")" -eq 1 ]
  acc_config_snapshot "$ACC_DIR/state/refused-after.sha256"
  acc_diff "$ACC_DIR/state/refused-before.sha256" "$ACC_DIR/state/refused-after.sha256"
}
