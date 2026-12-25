#!/usr/bin/env bats
# #64, AC-1.7: the SSH fix, then a restore of the backup it took, gives
# /etc/ssh/sshd_config back byte for byte, and sshd still validates. The
# commands as the CLI reference and Rollback & Recovery write them:
#   sudo bash scripts/provision-security.sh fix --fix ssh.password_auth_enabled
#   sudo bash scripts/rollback.sh --list
#   sudo bash scripts/rollback.sh --restore <backup> /etc/ssh/sshd_config
# ("the SSH fix backs up /etc/ssh/sshd_config every time it runs").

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

@test "AC-1.7: the SSH fix and the restore of its backup give sshd_config back byte for byte; sshd -t passes" {
  local pre="$ACC_DIR/state/sshd_config.before-fix" rc=0 new
  sudo cat /etc/ssh/sshd_config > "$pre"
  (cd "$REPO_ROOT" && sudo bash scripts/rollback.sh --list) > "$ACC_DIR/state/backups-before-fix" 2>&1
  (cd "$REPO_ROOT" && sudo timeout --kill-after=60 "$ACC_LIMIT_SHORT" bash scripts/provision-security.sh fix --fix ssh.password_auth_enabled) \
    > "$ACC_DIR/logs/fix-ssh.log" 2>&1 || rc=$?
  acc_note "- SSH fix: exit $rc"
  [ "$rc" -eq 0 ]
  (cd "$REPO_ROOT" && sudo bash scripts/rollback.sh --list) > "$ACC_DIR/state/backups-after-fix" 2>&1
  new="$(comm -13 <(sort "$ACC_DIR/state/backups-before-fix") <(sort "$ACC_DIR/state/backups-after-fix") | grep '^sshd_config_' || true)"
  echo "new backup: ${new:-none}"
  [ -n "$new" ]
  [[ "$new" != *$'\n'* ]]
  sudo cmp -- "/var/backups/linux-setup/$new" "$pre"
  (cd "$REPO_ROOT" && sudo timeout --kill-after=60 "$ACC_LIMIT_SHORT" bash scripts/rollback.sh --restore "$new" /etc/ssh/sshd_config) \
    > "$ACC_DIR/logs/restore-sshd_config.log" 2>&1 || rc=$?
  cat "$ACC_DIR/logs/restore-sshd_config.log"
  [ "$rc" -eq 0 ]
  sudo cmp -- /etc/ssh/sshd_config "$pre"
  sudo sshd -t
  acc_unit_active "$(acc_sshd_unit)"
}
