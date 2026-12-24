#!/usr/bin/env bats
# Tests for issue #64: SSH fix restore must reuse the backup path captured
# before the change, not compute a fresh timestamp.
# TDD: written before the fix. The date stub returns a NEW timestamp on
# every call, deterministically simulating the second-boundary crossing
# that breaks the restore in the buggy version.
# Runs under sudo on the disposable CI runner with a stubbed PATH. The fix
# asks the key login check first; key_login_yes.bash gives it a yes.

load key_login_yes

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  give_the_check_a_yes "$STUB" "$CALLS"

  # sshd -t always fails validation; -T -C answers the key login check;
  # other calls are logged
  cat > "$STUB/sshd" <<EOF
#!/usr/bin/env bash
echo "sshd \$*" >> "$CALLS"
if [ "\$1" = "-T" ] && [ "\${2:-}" = "-C" ]; then
  cat "$BATS_TEST_DIRNAME/fixtures/sshd-T-key-login.txt"
  exit 0
fi
for a in "\$@"; do [ "\$a" = "-t" ] && exit 1; done
exit 0
EOF
  chmod +x "$STUB/sshd"

  # date: new timestamp on every call (second-boundary simulation)
  printf '0' > "$STUB/date.counter"
  cat > "$STUB/date" <<EOF
#!/usr/bin/env bash
n=\$(cat "$STUB/date.counter")
n=\$((n + 1))
printf '%s' "\$n" > "$STUB/date.counter"
printf '2026-01-01_0000%02d\n' "\$n"
EOF
  chmod +x "$STUB/date"

  # fixture sshd_config (save and restore the original; needs root)
  sudo mkdir -p /etc/ssh
  ORIG="$STUB/sshd_config.orig"
  if [[ -f /etc/ssh/sshd_config ]]; then
    sudo cp -a /etc/ssh/sshd_config "$ORIG"
  else
    : > "$ORIG"
  fi
  printf 'PasswordAuthentication yes\n' | sudo tee /etc/ssh/sshd_config >/dev/null
}

teardown() {
  # ORIG is set only after setup saved the real sshd_config; without it
  # nothing was changed and nothing may be restored.
  [ -n "${ORIG:-}" ] || return 0
  sudo cp -a "$ORIG" /etc/ssh/sshd_config
  sudo rm -f /etc/ssh/sshd_config.bak.2026-01-01_*
  sudo rm -f /var/backups/linux-setup/sshd_config_2026-01-01_*
  rm -rf "$STUB"
}

run_provision() {
  run sudo env PATH="$STUB:$PATH" LS_SSHD_CONFIG="$STUB/sshd_config" \
    bash "$REPO_ROOT/scripts/provision-security.sh" "$@"
}

# The JSON of the run that just finished, taken from that run's own output
# (it logs "JSON:   <path>") and not from the newest file in the shared log
# directory, which another test may have written.
run_json() {
  local j
  j="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$j" ]
  printf '%s\n' "$j"
}

@test "SSH fix restores the original config when validation fails across a second boundary" {
  run_provision fix --fix ssh.password_auth_enabled
  [ "$status" -eq 0 ]
  run cat /etc/ssh/sshd_config
  [ "$output" = "PasswordAuthentication yes" ]
}

@test "SSH fix reports fix_applied false and fix_error when validation fails" {
  run_provision fix --fix ssh.password_auth_enabled
  [ "$status" -eq 0 ]
  local j
  j="$(run_json)"
  run sudo jq -r '.fix_applied' "$j"
  [ "$status" -eq 0 ]
  [ "$output" = "false" ]
  run sudo jq -r '.fix_error' "$j"
  [ "$status" -eq 0 ]
  [ "$output" = "sshd validation failed" ]
}

@test "SSH fix does not reload sshd when validation fails" {
  run_provision fix --fix ssh.password_auth_enabled
  [ "$status" -eq 0 ]
  ! grep -qE "^systemctl reload (ssh|sshd)(\.service)?$" "$CALLS"
}
