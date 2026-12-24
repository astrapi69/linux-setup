#!/usr/bin/env bats
# PIN: how harden, the SSH fix and the rollback reload sshd before the
# change: each calls systemctl reload sshd, by that name, whatever the SSH
# unit of the host is called. harden goes on whatever systemctl answers and
# records nothing about it; the fix and the rollback end with the exit code
# of systemctl when it fails. The change turns these cases.
#
# systemctl is the stand-in of ssh_reload_host.bash. The cases of the
# rollback need no root. The cases of harden and of the fix run as root on
# the disposable CI runner, as jail_reload.bats and ssh_fix_effective.bats
# do, and are skipped everywhere else.

load ssh_reload_host

DROPIN=/etc/ssh/sshd_config.d/00-linux-setup.conf

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  SSH_HOST="$STUB"
  ssh_reload_host "$STUB" "$CALLS"
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  if [ -n "${AS_ROOT:-}" ]; then
    if [ -f "$STUB/sshd_config.saved" ]; then
      sudo cp -a "$STUB/sshd_config.saved" /etc/ssh/sshd_config
    fi
    if [ -f "$STUB/dropin.saved" ]; then
      sudo cp -a "$STUB/dropin.saved" "$DROPIN"
    else
      sudo rm -f "$DROPIN"
    fi
    # The run wrote below $STUB as root.
    sudo rm -rf "$STUB"
  else
    rm -rf "$STUB"
  fi
}

# --- the rollback (scripts/rollback.sh) ---------------------------------------

# restore_sshd <kind>: rollback.sh --restore of a backup of sshd_config on a
# host of that kind; stdout and stderr in $output.
restore_sshd() {
  ssh_host "$1"
  TARGET="$STUB/root/etc/ssh/sshd_config"
  mkdir -p "$STUB/root/etc/ssh" "$STUB/backups"
  printf 'current\n' > "$TARGET"
  printf 'from-backup\n' > "$STUB/backups/sshd_config_2026-01-01_000000"
  printf '#!/usr/bin/env bash\necho "sshd $*" >> "%s"\nexit 0\n' "$CALLS" > "$STUB/sshd"
  chmod +x "$STUB/sshd"
  run env PATH="$STUB:$PATH" LS_BACKUP_DIR="$STUB/backups" LS_RESTORE_ROOT="$STUB/root" \
    bash "$REPO_ROOT/scripts/rollback.sh" --restore sshd_config_2026-01-01_000000 "$TARGET"
}

@test "PIN: a restore of sshd_config reloads sshd by that name where sshd.service runs" {
  restore_sshd sshd-runs
  [ "$status" -eq 0 ]
  [ "$(cat "$TARGET")" = "from-backup" ]
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload sshd" ]
}

@test "PIN: a restore of sshd_config reloads sshd by that name where ssh.service runs, and ends with the exit code of systemctl" {
  restore_sshd ssh-runs
  [ "$status" -eq 5 ]
  [ "$(cat "$TARGET")" = "from-backup" ]
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload sshd" ]
  [[ "$output" == *"Failed to reload sshd.service: Unit sshd.service not found."* ]]
  [[ "$output" != *"Restored "* ]]
}

@test "PIN: a restore of sshd_config reloads sshd by that name where no SSH unit runs" {
  restore_sshd ssh-socket-only
  [ "$status" -eq 5 ]
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload sshd" ]
}

# --- harden and the SSH fix (scripts/provision-security.sh, as root) ----------

# as_root: the stand-ins harden and the fix need besides systemctl, and the
# files of the runner they change, saved for teardown.
as_root() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  AS_ROOT=1
  local cmd
  for cmd in apt apt-get ufw rkhunter chkrootkit lynis sysctl curl gpg aide augenrules; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # sshd: -t passes, -T prints password login off, as after the fix.
  cat > "$STUB/sshd" <<EOF
#!/usr/bin/env bash
echo "sshd \$*" >> "$CALLS"
if [ "\$1" = "-T" ]; then
  printf 'permitrootlogin no\npasswordauthentication no\nmaxauthtries 3\nx11forwarding no\n'
fi
exit 0
EOF
  chmod +x "$STUB/sshd"
  # No venv and no pip install, but the real python3 for the report writers.
  cat > "$STUB/python3" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = "-m" ] && exit 0
exec /usr/bin/python3 "$@"
EOF
  chmod +x "$STUB/python3"
  # tee must pass stdin through: provision logs via exec > >(tee -a LOG)
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  sudo mkdir -p /etc/ssh/sshd_config.d
  if sudo test -f /etc/ssh/sshd_config; then
    sudo cp -a /etc/ssh/sshd_config "$STUB/sshd_config.saved"
  fi
  if sudo test -f "$DROPIN"; then
    sudo cp -a "$DROPIN" "$STUB/dropin.saved"
    sudo rm -f "$DROPIN"
  fi
}

# run_root <args>...: provision-security.sh as root with the stand-ins.
run_root() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$STUB/backups" \
    LS_SETTINGS_FILE="$STUB/settings.json" LS_SSHD_CONFIG_D="$STUB/sshd_config.d" \
    bash "$REPO_ROOT/scripts/provision-security.sh" "$@"
}

@test "PIN: harden reloads sshd by that name where ssh.service runs, and records nothing when systemctl fails" {
  as_root
  ssh_host ssh-runs
  run_root harden
  [ "$status" -eq 0 ]
  sudo test -f "$DROPIN"
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload sshd" ]
  local json
  json="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$json" ]
  [ "$(sudo jq -c '[.findings[]? | select(.id | startswith("ssh."))]' "$json")" = "[]" ]
}

# fix_host <kind>: the host for the SSH fix, with an sshd_config that has
# password login on.
fix_host() {
  as_root
  ssh_host "$1"
  mkdir -p "$STUB/sshd_config.d"
  printf 'PasswordAuthentication yes\n' | sudo tee /etc/ssh/sshd_config >/dev/null
}

@test "PIN: the SSH fix reloads sshd by that name where ssh.service runs, and ends with the exit code of systemctl" {
  fix_host ssh-runs
  run_root fix --fix ssh.password_auth_enabled
  [ "$status" -eq 5 ]
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload sshd" ]
  [[ "$output" == *"Failed to reload sshd.service: Unit sshd.service not found."* ]]
  [ "$(sudo cat /etc/ssh/sshd_config)" = "PasswordAuthentication no" ]
}

@test "PIN: the SSH fix reloads sshd by that name where sshd.service runs" {
  fix_host sshd-runs
  run_root fix --fix ssh.password_auth_enabled
  [ "$status" -eq 0 ]
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload sshd" ]
}
