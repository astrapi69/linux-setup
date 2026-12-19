#!/usr/bin/env bats
# Pin tests for the mode semantics of provision-security.sh (issue B3).
# Commit 1 of the RL-002 pair pins TODAY'S (defective) behavior and is
# green; the fix commit flips these assertions to the expected behavior.
# Stubbed PATH on the disposable CI runner: no real package manager,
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

@test "pin: audit mode currently enables UFW (defect)" {
  run_provision audit
  [ "$status" -eq 0 ]
  run grep -c "^ufw --force enable" "$CALLS"
  [ "$output" = "1" ]
}

@test "pin: audit mode currently installs packages twice (defect)" {
  run_provision audit
  [ "$status" -eq 0 ]
  run grep -c "^apt install" "$CALLS"
  [ "$output" = "2" ]
}

@test "pin: harden mode currently installs packages twice (defect)" {
  run_provision harden
  [ "$status" -eq 0 ]
  run grep -c "^apt install" "$CALLS"
  [ "$output" = "2" ]
}

@test "pin: fix mode currently provisions before fixing (defect)" {
  run_provision fix --fix firewall.disabled
  [ "$status" -eq 0 ]
  run grep -c "^apt install" "$CALLS"
  [ "$output" = "1" ]
}