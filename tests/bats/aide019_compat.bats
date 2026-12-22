#!/usr/bin/env bats
# Tests for issue #140: AIDE 0.19 compatibility.
# The 'database' directive was removed in v0.19 (use database_in), and
# aide must be called with an explicit --config.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}

@test "aide.conf uses database_in (database removed in AIDE 0.19)" {
  grep -q "^database_in=" "$REPO_ROOT/security/config/aide.conf"
  ! grep -q "^database=" "$REPO_ROOT/security/config/aide.conf"
}

@test "install-aide and check-aide pass --config explicitly" {
  grep -q -- "--config" "$REPO_ROOT/scripts/install-aide.sh"
  grep -q -- "--config" "$REPO_ROOT/scripts/check-aide.sh"
}

@test "tuned aide.conf passes aide --config-check (when aide installed)" {
  if ! command -v aide >/dev/null 2>&1; then
    skip "aide not installed"
  fi
  run aide --config-check --config "$REPO_ROOT/security/config/aide.conf"
  [ "$status" -eq 0 ]
}
