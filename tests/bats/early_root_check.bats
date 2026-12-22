#!/usr/bin/env bats
# Root check must run BEFORE any side effects: without root, harden must
# fail fast with a clear message and touch nothing (no mkdir/chown/tee).

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}

@test "harden without root fails fast with 'Run as root' and no side effects" {
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    skip "running as root"
  fi
  run bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -ne 0 ]
  [[ "$output" == *"Run as root"* ]]
  [[ "$output" != *"chown"* ]]
  [[ "$output" != *"Permission denied"* ]]
}

@test "plan mode works without root" {
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    skip "running as root"
  fi
  run bash "$REPO_ROOT/scripts/provision-security.sh" plan
  [ "$status" -eq 0 ]
}
