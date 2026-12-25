#!/usr/bin/env bats
# harden, the SSH fix and the rollback reload the SSH unit the host has:
# ssh.service on Debian and Ubuntu, sshd.service on Fedora, Arch and
# others, whichever of the two runs. Where neither runs they reload
# nothing: sshd reads its configuration when it starts (sshd(8)). A reload
# that fails is reported as each of them reports its other failures:
# harden goes on and records a finding, the fix is not applied and puts
# sshd_config back, the rollback exits 1 and leaves the restored file in
# place. None of them starts, stops or restarts sshd.
#
# systemctl is the stand-in of ssh_reload_host.bash. The cases of
# reload_ssh_unit and of the rollback need no root. The cases of harden and
# of the fix run as root on the disposable CI runner, as jail_reload.bats
# and ssh_fix_effective.bats do, and are skipped everywhere else.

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

# --- reload_ssh_unit and ssh_unit_name (scripts/common.sh) -------------------

# reload <kind>: reload_ssh_unit on a host of that kind (ssh_host).
reload() {
  ssh_host "$1"
  # shellcheck source=../../scripts/common.sh
  source "$REPO_ROOT/scripts/common.sh"
  PATH="$STUB:$PATH" run reload_ssh_unit
}

@test "reload_ssh_unit reloads ssh.service where that unit runs sshd" {
  reload ssh-runs
  [ "$status" -eq 0 ]
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload ssh.service" ]
  [ -z "$(ssh_unit_changes "$CALLS")" ]
}

@test "reload_ssh_unit reloads sshd.service where that unit runs sshd" {
  reload sshd-runs
  [ "$status" -eq 0 ]
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload sshd.service" ]
  [ -z "$(ssh_unit_changes "$CALLS")" ]
}

@test "reload_ssh_unit reloads ssh.service once where sshd.service is its alias" {
  reload ssh-alias-runs
  [ "$status" -eq 0 ]
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload ssh.service" ]
  [ -z "$(ssh_unit_changes "$CALLS")" ]
}

@test "reload_ssh_unit reloads nothing where sshd does not run" {
  reload ssh-socket-only
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$(ssh_reloads "$CALLS")" ]
  [ -z "$(ssh_unit_changes "$CALLS")" ]
}

@test "reload_ssh_unit fails with a line that names the unit when its reload fails" {
  reload ssh-reload-fails
  [ "$status" -eq 1 ]
  [[ "$output" == *"systemctl reload ssh.service failed; reload it with sudo systemctl reload ssh.service once the cause is fixed"* ]]
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload ssh.service" ]
  [ -z "$(ssh_unit_changes "$CALLS")" ]
}

@test "reload_ssh_unit fails where systemctl is missing" {
  mkdir "$STUB/empty"
  run env PATH="$STUB/empty" /bin/bash -c 'source "$1" && reload_ssh_unit' _ "$REPO_ROOT/scripts/common.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"systemctl not found: sshd was not reloaded; reload it by hand so that it reads the changed configuration"* ]]
}

@test "ssh_unit_name names the SSH unit systemd has loaded" {
  # shellcheck source=../../scripts/common.sh
  source "$REPO_ROOT/scripts/common.sh"
  local entry kind expected
  for entry in ssh-runs:ssh.service ssh-alias-runs:ssh.service ssh-socket-only:ssh.service sshd-runs:sshd.service; do
    kind="${entry%%:*}"
    expected="${entry#*:}"
    echo "case: $kind"
    ssh_host "$kind"
    PATH="$STUB:$PATH" run ssh_unit_name
    [ "$status" -eq 0 ]
    [ "$output" = "$expected" ]
  done
  # A host where systemd has loaded neither.
  : > "$STUB/units.loaded"
  PATH="$STUB:$PATH" run ssh_unit_name
  [ "$status" -eq 1 ]
  [ -z "$output" ]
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
  # The runtime directory sshd -t needs is there, so the restore creates
  # none (ensure_sshd_runtime_dir, common.sh; sshd_config_readable.bats has
  # the cases where it is missing).
  mkdir -p "$STUB/run/sshd"
  run env PATH="$STUB:$PATH" LS_BACKUP_DIR="$STUB/backups" LS_RESTORE_ROOT="$STUB/root" \
    LS_SSHD_RUNTIME_DIR="$STUB/run/sshd" \
    bash "$REPO_ROOT/scripts/rollback.sh" --restore sshd_config_2026-01-01_000000 "$TARGET"
}

@test "a restore of sshd_config reloads ssh.service where that unit runs sshd" {
  restore_sshd ssh-runs
  [ "$status" -eq 0 ]
  [ "$(cat "$TARGET")" = "from-backup" ]
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload ssh.service" ]
  [ -z "$(ssh_unit_changes "$CALLS")" ]
  [[ "$output" == *"Restored $STUB/backups/sshd_config_2026-01-01_000000 -> $TARGET"* ]]
}

@test "a restore of sshd_config reloads sshd.service where that unit runs sshd" {
  restore_sshd sshd-runs
  [ "$status" -eq 0 ]
  [ "$(cat "$TARGET")" = "from-backup" ]
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload sshd.service" ]
  [ -z "$(ssh_unit_changes "$CALLS")" ]
}

@test "a restore of sshd_config reloads nothing where sshd does not run" {
  restore_sshd ssh-socket-only
  [ "$status" -eq 0 ]
  [ "$(cat "$TARGET")" = "from-backup" ]
  [ -z "$(ssh_reloads "$CALLS")" ]
  [ -z "$(ssh_unit_changes "$CALLS")" ]
}

@test "a restore of sshd_config whose reload fails exits 1 and leaves the restored file in place" {
  restore_sshd ssh-reload-fails
  [ "$status" -eq 1 ]
  [ "$(cat "$TARGET")" = "from-backup" ]
  [[ "$output" == *"The SSH unit could not be reloaded: the restored file $TARGET is left in place but is not applied"* ]]
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload ssh.service" ]
  [ -z "$(ssh_unit_changes "$CALLS")" ]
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
  # sshd: -t passes, -T prints password login off, as after the fix. -T -C,
  # the question of the key login check (scripts/check-ssh-key-login.sh),
  # prints a configuration that lets a user in with a key, as in
  # ssh_baseline.bats.
  cat > "$STUB/sshd" <<EOF
#!/usr/bin/env bash
echo "sshd \$*" >> "$CALLS"
if [ "\$1" = "-T" ] && [ "\${2:-}" = "-C" ]; then
  cat "$BATS_TEST_DIRNAME/fixtures/sshd-T-key-login.txt"
elif [ "\$1" = "-T" ]; then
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

# give_the_user_a_key: harden applies the SSH baseline only where the key
# login check confirms key login over SSH for the invoking user, so the
# harden cases give the user who runs them a key, as ssh_baseline.bats
# does: getent names a home below $STUB for that user, a key made now goes
# into its ~/.ssh/authorized_keys, and the sshd_config the check reads
# (LS_SSHD_CONFIG, run_mode) lets keys in. The sshd stand-in of as_root
# answers the check's sshd -T -C, and systemctl show answers for the SSH
# unit (ssh_reload_host.bash).
give_the_user_a_key() {
  local user_name home
  user_name="$(id -un)"
  home="$STUB/home"
  mkdir -m 0755 "$home"
  cat > "$STUB/getent" <<EOF
#!/usr/bin/env bash
if [ "\$#" -eq 3 ] && [ "\$1" = passwd ] && [ "\$2" = -- ] && [ "\$3" = "$user_name" ]; then
  printf '%s:x:%s:%s::%s:/bin/bash\n' "$user_name" "$(id -u)" "$(id -g)" "$home"
  exit 0
fi
exec /usr/bin/getent "\$@"
EOF
  chmod +x "$STUB/getent"
  ssh-keygen -q -t ed25519 -N "" -C "ssh-reload-unit-test" -f "$STUB/key"
  install -d -m 0700 "$home/.ssh"
  install -m 0600 "$STUB/key.pub" "$home/.ssh/authorized_keys"
  printf 'PubkeyAuthentication yes\n' > "$STUB/sshd_config"
}

# run_mode <args>...: provision-security.sh as root with the stand-ins; the
# path of this run's JSON in JSON, taken from the run's own output.
run_mode() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$STUB/backups" \
    LS_SETTINGS_FILE="$STUB/settings.json" LS_SSHD_CONFIG_D="$STUB/sshd_config.d" \
    LS_SSHD_CONFIG="$STUB/sshd_config" \
    bash "$REPO_ROOT/scripts/provision-security.sh" "$@"
  JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$JSON" ]
}

# finding <id>: the findings of the run's JSON with that id, as a JSON list.
finding() {
  sudo jq -c --arg id "$1" '[.findings[]? | select(.id == $id)]' "$JSON"
}

# key <name>: a top-level key of the run's JSON, "absent" when not written.
key() {
  sudo jq -r --arg k "$1" 'if has($k) then .[$k] else "absent" end' "$JSON"
}

@test "harden reloads ssh.service after sshd -t where that unit runs sshd" {
  as_root
  ssh_host ssh-runs
  give_the_user_a_key
  run_mode harden
  [ "$status" -eq 0 ]
  [ "$(finding ssh.baseline_not_applied)" = "[]" ]
  sudo test -f "$DROPIN"
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload ssh.service" ]
  local t_line reload_line
  t_line="$(grep -n '^sshd -t' "$CALLS" | head -n 1 | cut -d: -f1)"
  reload_line="$(grep -n '^systemctl reload ssh.service$' "$CALLS" | head -n 1 | cut -d: -f1)"
  [ "$t_line" -lt "$reload_line" ]
  [ -z "$(ssh_unit_changes "$CALLS")" ]
  [ "$(finding ssh.baseline_not_reloaded)" = "[]" ]
}

@test "harden reloads sshd.service where that unit runs sshd" {
  as_root
  ssh_host sshd-runs
  give_the_user_a_key
  run_mode harden
  [ "$status" -eq 0 ]
  [ "$(finding ssh.baseline_not_applied)" = "[]" ]
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload sshd.service" ]
  [ -z "$(ssh_unit_changes "$CALLS")" ]
  [ "$(finding ssh.baseline_not_reloaded)" = "[]" ]
}

@test "harden installs the drop-in and reloads nothing where sshd does not run" {
  as_root
  ssh_host ssh-socket-only
  give_the_user_a_key
  run_mode harden
  [ "$status" -eq 0 ]
  [ "$(finding ssh.baseline_not_applied)" = "[]" ]
  sudo test -f "$DROPIN"
  [ -z "$(ssh_reloads "$CALLS")" ]
  [ -z "$(ssh_unit_changes "$CALLS")" ]
  [ "$(finding ssh.baseline_not_reloaded)" = "[]" ]
}

@test "harden reports a reload of the SSH unit that fails as a warning and a finding and goes on" {
  as_root
  ssh_host ssh-reload-fails
  give_the_user_a_key
  run_mode harden
  [ "$status" -eq 0 ]
  [ "$(finding ssh.baseline_not_applied)" = "[]" ]
  sudo test -f "$DROPIN"
  [[ "$output" == *"The SSH unit could not be reloaded: the SSH baseline drop-in is installed but takes effect only when sshd is reloaded or restarted"* ]]
  local found
  found="$(finding ssh.baseline_not_reloaded)"
  [ "$(jq 'length' <<<"$found")" -eq 1 ]
  [ "$(jq -r '.[0].title' <<<"$found")" = "The SSH baseline drop-in was installed, but the SSH unit could not be reloaded (systemctl reload failed)" ]
  [ "$(jq -r '.[0].severity' <<<"$found")" = "high" ]
  [ "$(jq -r '.[0].status' <<<"$found")" = "unfixed" ]
  [ "$(jq -r '.[0].source' <<<"$found")" = "ssh" ]
  [ -z "$(ssh_unit_changes "$CALLS")" ]
  # The run went on to its end.
  grep -q '^systemctl enable --now auditd fail2ban apparmor$' "$CALLS"
  [ "$(sudo jq -r '.finished // empty' "$JSON")" != "" ]
}

# fix_host <kind>: the host for the SSH fix, with an sshd_config that has
# password login on.
fix_host() {
  as_root
  ssh_host "$1"
  mkdir -p "$STUB/sshd_config.d"
  printf 'PasswordAuthentication yes\n' | sudo tee /etc/ssh/sshd_config >/dev/null
}

@test "the SSH fix reloads ssh.service where that unit runs sshd" {
  fix_host ssh-runs
  run_mode fix --fix ssh.password_auth_enabled
  [ "$status" -eq 0 ]
  [ "$(key fix_applied)" = "true" ]
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload ssh.service" ]
  [ -z "$(ssh_unit_changes "$CALLS")" ]
  [ "$(sudo cat /etc/ssh/sshd_config)" = "PasswordAuthentication no" ]
}

@test "the SSH fix reloads sshd.service where that unit runs sshd" {
  fix_host sshd-runs
  run_mode fix --fix ssh.password_auth_enabled
  [ "$status" -eq 0 ]
  [ "$(key fix_applied)" = "true" ]
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload sshd.service" ]
  [ -z "$(ssh_unit_changes "$CALLS")" ]
}

@test "the SSH fix is applied without a reload where sshd does not run" {
  fix_host ssh-socket-only
  run_mode fix --fix ssh.password_auth_enabled
  [ "$status" -eq 0 ]
  [ "$(key fix_applied)" = "true" ]
  [ -z "$(ssh_reloads "$CALLS")" ]
  [ -z "$(ssh_unit_changes "$CALLS")" ]
  [ "$(sudo cat /etc/ssh/sshd_config)" = "PasswordAuthentication no" ]
}

@test "the SSH fix whose reload fails is not applied and puts sshd_config back" {
  fix_host ssh-reload-fails
  run_mode fix --fix ssh.password_auth_enabled
  [ "$status" -eq 0 ]
  [ "$(key fix_applied)" = "false" ]
  [ "$(key fix_note)" = "absent" ]
  [ "$(key fix_error)" = "The SSH unit could not be reloaded (systemctl reload failed); sshd_config was put back" ]
  [ "$(sudo cat /etc/ssh/sshd_config)" = "PasswordAuthentication yes" ]
  [ "$(ssh_reloads "$CALLS")" = "systemctl reload ssh.service" ]
  [ -z "$(ssh_unit_changes "$CALLS")" ]
}
