#!/usr/bin/env bats
# Pin tests for issue #9: SSH/UFW lockout risk in provision-security.sh.
# RL-002 commit 1: pins today's (defective) behaviour — green on today's
# code. The fix commit flips the assertions.
# Stubbed PATH on the disposable CI runner; no real package manager,
# firewall or systemd is touched.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sed sshd; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
}

teardown() {
  rm -rf "$STUB"
}

run_provision() {
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" "$@"
}

@test "pin: harden enables UFW before allowing OpenSSH (defect)" {
  run_provision harden
  [ "$status" -eq 0 ]
  local enable_line allow_line
  enable_line="$(grep -n "^ufw --force enable" "$CALLS" | head -1 | cut -d: -f1)"
  allow_line="$(grep -n "^ufw allow OpenSSH" "$CALLS" | head -1 | cut -d: -f1)"
  [ -n "$enable_line" ]
  [ -n "$allow_line" ]
  # DEFECT: enable comes before allow
  [ "$enable_line" -lt "$allow_line" ]
}

@test "pin: SSH fix reloads sshd without sshd -t validation (defect)" {
  run_provision fix --fix ssh.password_auth_enabled
  [ "$status" -eq 0 ]
  # DEFECT: no sshd -t validation before reload
  run grep -c "^sshd -t" "$CALLS"
  [ "$output" = "0" ]
}