#!/usr/bin/env bats
# The SSH password fix (ssh.password_auth_enabled) and key login over SSH.
# The fix sets PasswordAuthentication no in /etc/ssh/sshd_config: on a
# machine reached over SSH only with a password that ends the access.
#
# sshd is a stub: -t succeeds, -T -C (the question of
# scripts/check-ssh-key-login.sh) prints fixtures/sshd-T-key-login.txt, -T
# alone prints $STUB/sshd.T, the effective configuration the fix reads after
# its change. getent names a home below $STUB for the user who runs the
# tests, so no test writes into a real home; a key, when a test gives one,
# is made at test time. LS_SSHD_CONFIG names an sshd_config below $STUB for
# the Match and Include lines the check reads; systemctl show answers for
# the SSH unit as openssh-server's ssh.service does (ssh_unit_stub.bash).
# Runs as root on the disposable CI runner: the fix edits
# /etc/ssh/sshd_config, which setup saves and teardown puts back.

load ssh_unit_stub

SSHD_FIXTURE='Include /etc/ssh/sshd_config.d/*.conf
PasswordAuthentication yes'

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  DROPINS="$STUB/sshd_config.d"
  mkdir -p "$DROPINS"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw rkhunter chkrootkit lynis; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  write_systemctl_stub "$STUB" "$CALLS"
  printf '#!/usr/bin/env bash\necho "sudo $*" >> "%s"\nexec "$@"\n' "$CALLS" > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  cat > "$STUB/sshd" <<EOF
#!/usr/bin/env bash
echo "sshd \$*" >> "$CALLS"
if [ "\$1" = "-T" ] && [ "\${2:-}" = "-C" ]; then
  cat "$BATS_TEST_DIRNAME/fixtures/sshd-T-key-login.txt"
  exit 0
fi
for a in "\$@"; do
  case "\$a" in
    -t) exit 0 ;;
    -T) cat "$STUB/sshd.T" 2>/dev/null; exit 0 ;;
  esac
done
exit 0
EOF
  chmod +x "$STUB/sshd"
  printf 'port 22\npasswordauthentication no\n' > "$STUB/sshd.T"
  USER_NAME="$(id -un)"
  FAKE_HOME="$STUB/home"
  mkdir -m 0755 "$FAKE_HOME"
  KEYS="$FAKE_HOME/.ssh/authorized_keys"
  cat > "$STUB/getent" <<EOF
#!/usr/bin/env bash
if [ "\$#" -eq 3 ] && [ "\$1" = passwd ] && [ "\$2" = -- ] && [ "\$3" = "$USER_NAME" ]; then
  printf '%s:x:%s:%s::%s:/bin/bash\n' "$USER_NAME" "$(id -u)" "$(id -g)" "$FAKE_HOME"
  exit 0
fi
exec /usr/bin/getent "\$@"
EOF
  chmod +x "$STUB/getent"
  printf 'PubkeyAuthentication yes\n' > "$STUB/sshd_config"

  sudo mkdir -p /etc/ssh
  ORIG="$STUB/sshd_config.orig"
  if [[ -f /etc/ssh/sshd_config ]]; then
    sudo cp -a /etc/ssh/sshd_config "$ORIG"
  else
    : > "$ORIG"
  fi
  printf '%s\n' "$SSHD_FIXTURE" | sudo tee /etc/ssh/sshd_config >/dev/null
}

teardown() {
  # ORIG is set only after setup saved the real sshd_config; without it
  # nothing was changed and nothing may be restored.
  [ -n "${ORIG:-}" ] || return 0
  sudo cp -a "$ORIG" /etc/ssh/sshd_config
  sudo rm -rf "$STUB"
}

give_the_user_a_key() {
  ssh-keygen -q -t ed25519 -N "" -C "ssh-fix-key-login-test" -f "$STUB/key"
  install -d -m 0700 "$FAKE_HOME/.ssh"
  install -m 0600 "$STUB/key.pub" "$KEYS"
}

# Run the fix as root through sudo (SUDO_USER names the user who runs the
# tests); arguments of the form NAME=VALUE go into its environment. Leaves
# the path of this run's JSON in JSON, taken from the run's own output.
run_fix() {
  run sudo env PATH="$STUB:$PATH" LS_SSHD_CONFIG="$STUB/sshd_config" LS_SSHD_CONFIG_D="$DROPINS" \
    LS_BACKUP_DIR="$STUB/backups" "$@" \
    bash "$REPO_ROOT/scripts/provision-security.sh" fix --fix ssh.password_auth_enabled
  JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$JSON" ]
}

# A top-level key of the run's JSON, "absent" when the run did not write it.
key() {
  sudo jq -r --arg k "$1" 'if has($k) then .[$k] else "absent" end' "$JSON"
}

# How many calls of the stubs start with $1.
calls() {
  grep -c "^$1" "$CALLS" || true
}

@test "the SSH password fix switches password login off when the user can log in with a key" {
  give_the_user_a_key
  run_fix
  [ "$status" -eq 0 ]
  [ "$(key fix_applied)" = "true" ]
  [ "$(key fix_note)" = "SSH password auth disabled" ]
  run sudo cat /etc/ssh/sshd_config
  [ "$output" = "Include /etc/ssh/sshd_config.d/*.conf
PasswordAuthentication no" ]
  [ "$(calls 'systemctl reload sshd')" = "1" ]
}

# Today: the fix does not ask the check, so it switches password login off
# for a user without a key as well.
@test "PIN: the SSH password fix switches password login off without asking the key login check" {
  run_fix
  [ "$status" -eq 0 ]
  [ "$(key fix_applied)" = "true" ]
  run sudo cat /etc/ssh/sshd_config
  [ "$output" = "Include /etc/ssh/sshd_config.d/*.conf
PasswordAuthentication no" ]
  [ "$(calls 'systemctl reload sshd')" = "1" ]
  [ "$(calls 'sshd -T -C')" = "0" ]
}
