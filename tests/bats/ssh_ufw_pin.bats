#!/usr/bin/env bats
# Fix tests for issue #9: SSH/UFW lockout risk in provision-security.sh.
# RL-002 commit 2: flips the pin assertions to the correct behaviour —
# allow OpenSSH before enabling UFW, and validate sshd before reload.
# Stubbed PATH on the disposable CI runner; no real package manager,
# firewall or systemd is touched. The SSH fix asks the key login check
# first; key_login_yes.bash gives it a yes.

load key_login_yes

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sed curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  # sshd: logs its call; -T prints an effective configuration with password
  # login off, as sshd -T does after the SSH fix, which reloads sshd only
  # then.
  # sshd -T -C answers the key login check the fix asks first.
  printf '#!/usr/bin/env bash\necho "sshd $*" >> "%s"\nif [ "$1" = "-T" ] && [ "${2:-}" = "-C" ]; then cat "%s"; exit 0; fi\nif [ "$1" = "-T" ]; then echo "passwordauthentication no"; fi\nexit 0\n' \
    "$CALLS" "$BATS_TEST_DIRNAME/fixtures/sshd-T-key-login.txt" > "$STUB/sshd"
  chmod +x "$STUB/sshd"
}

teardown() {
  rm -rf "$STUB"
}

run_provision() {
  run sudo env PATH="$STUB:$PATH" LS_SSHD_CONFIG="$STUB/sshd_config" \
    bash "$REPO_ROOT/scripts/provision-security.sh" "$@"
}

@test "harden allows OpenSSH before enabling UFW" {
  run_provision harden
  [ "$status" -eq 0 ]
  local enable_line allow_line
  enable_line="$(grep -n "^ufw --force enable" "$CALLS" | head -1 | cut -d: -f1)"
  allow_line="$(grep -n "^ufw allow OpenSSH" "$CALLS" | head -1 | cut -d: -f1)"
  [ -n "$enable_line" ]
  [ -n "$allow_line" ]
  [ "$allow_line" -lt "$enable_line" ]
}

@test "SSH fix validates sshd_config before reload" {
  give_the_check_a_yes "$STUB" "$CALLS"
  run_provision fix --fix ssh.password_auth_enabled
  [ "$status" -eq 0 ]
  run grep -c "^sshd -t" "$CALLS"
  [ "$status" -eq 0 ]
  [ "$output" -ge 1 ]
  local check_line reload_line
  check_line="$(grep -n "^sshd -t" "$CALLS" | head -n 1 | cut -d: -f1)"
  reload_line="$(grep -n "^systemctl reload ssh.service$" "$CALLS" | head -n 1 | cut -d: -f1)"
  [ -n "$reload_line" ]
  [ "$check_line" -lt "$reload_line" ]
}