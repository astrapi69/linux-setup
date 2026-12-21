#!/usr/bin/env bats
# Tests for issue #75 remainder: weekly AIDE check timer, canonical design.
# Static pins, no root needed.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}

@test "aide-check units exist and execute the root-owned installed script" {
  local svc="$REPO_ROOT/security/systemd/aide-check.service"
  [ -f "$svc" ]
  run grep "^ExecStart=" "$svc"
  [[ "$output" == *"/usr/local/lib/linux-setup/scripts/check-aide.sh"* ]]
  [[ "$output" != *'${LS_REPO}'* ]]
}

@test "aide-check timer runs weekly" {
  run grep "^OnCalendar=" "$REPO_ROOT/security/systemd/aide-check.timer"
  [[ "$output" == *"Sun"* ]]
}

@test "install-aide installs check-aide.sh root-owned and enables the timer" {
  local s="$REPO_ROOT/scripts/install-aide.sh"
  grep -q 'LS_LIB/check-aide.sh' "$s"
  grep -q "/usr/local/lib/linux-setup/scripts" "$s"
  grep -q "aide-check.timer" "$s"
}
