#!/usr/bin/env bats
# Mode semantics tests for provision-security.sh (issue #5).
# Flipped from the pin commit by the fix commit (RL-002): audit is
# read-only, harden provisions exactly once, fix applies only the
# targeted fix. Stubbed PATH on the disposable CI runner; no real package
# manager, firewall or systemd is touched.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sed sshd curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # sshd -T prints a configuration that names no port, so the firewall fix
  # knows the port of the SSH server (22) and goes on to enable UFW.
  printf '#!/usr/bin/env bash\necho "sshd $*" >> "%s"\nif [ "$1" = -T ]; then echo "permitrootlogin no"; fi\nexit 0\n' "$CALLS" > "$STUB/sshd"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
}

teardown() {
  rm -rf "$STUB"
}

run_provision() {
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" "$@"
}

@test "audit mode does not enable the firewall" {
  run_provision audit
  [ "$status" -eq 0 ]
  run grep -c "^ufw --force enable" "$CALLS"
  [ "$output" = "0" ]
}

@test "audit mode installs no packages" {
  run_provision audit
  [ "$status" -eq 0 ]
  run grep -c "^apt install" "$CALLS"
  [ "$output" = "0" ]
}

@test "audit mode runs the read-only lynis audit once" {
  run_provision audit
  [ "$status" -eq 0 ]
  run grep -c "^lynis audit" "$CALLS"
  [ "$output" = "1" ]
}

@test "harden mode installs packages exactly once" {
  run_provision harden
  [ "$status" -eq 0 ]
  run grep -c "^apt install" "$CALLS"
  [ "$output" = "1" ]
}

@test "fix mode applies the targeted fix without provisioning" {
  run_provision fix --fix firewall.disabled
  [ "$status" -eq 0 ]
  run grep -c "^apt install" "$CALLS"
  [ "$output" = "0" ]
  run grep -c "^ufw --force enable" "$CALLS"
  [ "$output" = "1" ]
}