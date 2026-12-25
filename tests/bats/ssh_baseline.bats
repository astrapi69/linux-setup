#!/usr/bin/env bats
# Tests for issue #66: SSH baseline drop-in following dev-sec ssh-hardening.
# TDD: written before the implementation. Harden tests run under sudo on
# the disposable CI runner with a stubbed PATH.
#
# harden applies the baseline only where the invoking user can log in over
# SSH with a key (scripts/check-ssh-key-login.sh, tests/bats/ssh_key_login.bats).
# So the harden tests here give the user who runs them a key, made at test
# time: getent names a home below $STUB for that user, and the key goes into
# its ~/.ssh/authorized_keys, so no test writes into a real home. The check
# reads the Match and Include lines of the sshd_config LS_SSHD_CONFIG names,
# here one below $STUB, not the runner's own. systemctl show answers for
# the SSH unit as openssh-server's ssh.service does (ssh_unit_stub.bash).

load ssh_unit_stub

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw rkhunter chkrootkit lynis sed sysctl curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  write_systemctl_stub "$STUB" "$CALLS"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  # sshd stub: -t succeeds, -T dumps an effective configuration that matches
  # the baseline and lets a user log in with a key.
  cat > "$STUB/sshd" <<EOF
#!/usr/bin/env bash
echo "sshd \$*" >> "$CALLS"
if [ "\$1" = "-T" ]; then
  cat "$BATS_TEST_DIRNAME/fixtures/sshd-T-key-login.txt"
fi
exit 0
EOF
  chmod +x "$STUB/sshd"
  # getent passwd -- <the user who runs the tests>: that account with a home
  # below $STUB; anything else from the real getent.
  USER_NAME="$(id -un)"
  FAKE_HOME="$STUB/home"
  mkdir -m 0755 "$FAKE_HOME"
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
}

teardown() {
  # Only the CI runner is disposable; a skipped test must not delete a real file.
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    sudo rm -f /etc/ssh/sshd_config.d/00-linux-setup.conf
    sudo rm -rf "$STUB"
  fi
  rm -rf "$STUB"
}

# A key for the user who runs the tests, made now, in the
# ~/.ssh/authorized_keys of the home getent names.
give_the_user_a_key() {
  ssh-keygen -q -t ed25519 -N "" -C "ssh-baseline-test" -f "$STUB/key"
  install -d -m 0700 "$FAKE_HOME/.ssh"
  install -m 0600 "$STUB/key.pub" "$FAKE_HOME/.ssh/authorized_keys"
}

DROPIN="$BATS_TEST_DIRNAME/../../security/config/ssh/00-linux-setup.conf"

@test "SSH baseline drop-in exists with the core directives" {
  [ -f "$DROPIN" ]
  for directive in "PermitRootLogin no" "PasswordAuthentication no" "MaxAuthTries 3" \
                   "LoginGraceTime 30" "X11Forwarding no" "ClientAliveInterval 300" \
                   "Ciphers" "MACs" "KexAlgorithms"; do
    grep -qi "^$directive" "$DROPIN"
  done
}

@test "harden installs the drop-in and validates before reload" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  give_the_user_a_key
  run sudo env PATH="$STUB:$PATH" LS_SSHD_CONFIG="$STUB/sshd_config" \
    bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  [ -f /etc/ssh/sshd_config.d/00-linux-setup.conf ]
  local t_line reload_line
  t_line="$(grep -n "^sshd -t" "$CALLS" | head -1 | cut -d: -f1)"
  reload_line="$(grep -n "^systemctl reload ssh.service$" "$CALLS" | head -1 | cut -d: -f1)"
  [ -n "$t_line" ]
  [ -n "$reload_line" ]
  [ "$t_line" -lt "$reload_line" ]
}

@test "harden removes the drop-in when sshd -t fails" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  cat > "$STUB/sshd" <<EOF
#!/usr/bin/env bash
echo "sshd \$*" >> "$CALLS"
for a in "\$@"; do [ "\$a" = "-t" ] && exit 1; done
if [ "\$1" = "-T" ]; then
  cat "$BATS_TEST_DIRNAME/fixtures/sshd-T-key-login.txt"
fi
exit 0
EOF
  chmod +x "$STUB/sshd"
  give_the_user_a_key
  run sudo env PATH="$STUB:$PATH" LS_SSHD_CONFIG="$STUB/sshd_config" \
    bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  [ ! -f /etc/ssh/sshd_config.d/00-linux-setup.conf ]
  ! grep -qE "^systemctl reload (ssh|sshd)(\.service)?$" "$CALLS"
}

@test "verify-security-json emits findings for deviating SSH settings" {
  cat > "$STUB/sshd" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "-T" ]; then
  printf 'permitrootlogin yes\npasswordauthentication yes\nmaxauthtries 6\nx11forwarding yes\n'
fi
exit 0
EOF
  chmod +x "$STUB/sshd"
  OUT="$STUB/report.json"
  run env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
  run jq -r '[.findings[] | select(.source == "ssh")] | length' "$OUT"
  [ "$output" -ge 2 ]
  run jq -r '.findings[] | select(.id == "ssh.permitrootlogin") | .severity' "$OUT"
  [ "$output" = "high" ]
}

@test "verify-security-json emits no SSH findings when settings match" {
  OUT="$STUB/report.json"
  run env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
  run jq -r '[.findings[] | select(.source == "ssh")] | length' "$OUT"
  [ "$output" = "0" ]
}
