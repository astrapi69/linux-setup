#!/usr/bin/env bats
# Tests for issue #113 minors: stale report advice, jq dependency.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}

@test "provision report Next Steps no longer reference removed timers or manual updates" {
  run grep -q "linux-setup-audit.timer" "$REPO_ROOT/scripts/provision-security.sh"
  [ "$status" -eq 1 ]
  ! grep -q "dpkg-reconfigure -plow unattended-upgrades" "$REPO_ROOT/scripts/provision-security.sh"
}

@test "compliance-scan.sh does not depend on jq" {
  ! grep -q "jq " "$REPO_ROOT/scripts/compliance-scan.sh"
}
