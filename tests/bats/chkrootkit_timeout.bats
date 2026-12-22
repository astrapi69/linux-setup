#!/usr/bin/env bats
# Tests for issue #147: bounded chkrootkit runs + permission-aware AIDE check.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}

@test "harden runs chkrootkit under timeout" {
  run grep -A1 "Quick chkrootkit run" "$REPO_ROOT/scripts/provision-security.sh"
  [[ "$output" == *"timeout"* ]]
}

@test "daily cron runs chkrootkit under timeout" {
  run grep "chkrootkit" "$REPO_ROOT/etc/cron.daily/chkrootkit.sh"
  [[ "$output" == *"timeout"* ]]
}

@test "AIDE DB check is permission-aware (no false not_initialized)" {
  run grep -c "LS_AIDE_DB" "$REPO_ROOT/scripts/verify-security-json.sh"
  [ "$output" -ge 1 ]
  grep -q "cannot read\|not readable\|permission" "$REPO_ROOT/scripts/verify-security-json.sh"
}
