#!/usr/bin/env bats
# Tests for issue #69: consolidate the competing systemd timer designs.
# Canonical design: daily 07:00, unit files in security/systemd/ as the
# single source of truth, executed scripts installed root-owned under
# /usr/local/lib/linux-setup/scripts (issue #63).
# TDD: written before the consolidation. Static pins, no root needed.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}

@test "dead linux-setup-audit timer design is removed" {
  [ ! -f "$REPO_ROOT/systemd/linux-setup-audit.timer" ]
}

@test "canonical unit executes the root-owned installed script" {
  run grep "^ExecStart=" "$REPO_ROOT/security/systemd/security-check.service"
  [[ "$output" == *"/usr/local/lib/linux-setup/scripts/verify-security.sh"* ]]
  [[ "$output" != *'${LS_REPO}'* ]]
  [[ "$output" != *"/usr/local/bin/security_check.sh"* ]]
}

@test "canonical timer runs daily at 07:00" {
  run grep "^OnCalendar=" "$REPO_ROOT/security/systemd/security-check.timer"
  [ "$output" = "OnCalendar=*-*-* 07:00:00" ]
}

@test "provision installs the unit from security/systemd (single source of truth)" {
  run grep -Fc 'SYS_DIR}/security-check' "$REPO_ROOT/scripts/provision-security.sh"
  [ "$output" -ge 2 ]
  # no inline ExecStart heredoc anymore
  run grep -c "^ExecStart=" "$REPO_ROOT/scripts/provision-security.sh"
  [ "$output" = "0" ]
}

@test "install-security-timer installs the verify scripts to the root-owned path" {
  run grep -c "/usr/local/lib/linux-setup/scripts" "$REPO_ROOT/scripts/install-security-timer.sh"
  [ "$output" -ge 1 ]
  ! grep -q "security_check.sh" "$REPO_ROOT/scripts/install-security-timer.sh"
}

@test "install-security installs the verify scripts to the root-owned path" {
  run grep -c "/usr/local/lib/linux-setup/scripts" "$REPO_ROOT/scripts/install-security.sh"
  [ "$output" -ge 1 ]
  ! grep -q "security_check.sh" "$REPO_ROOT/scripts/install-security.sh"
}

@test "legacy standalone security_check.sh is removed" {
  [ ! -f "$REPO_ROOT/security/security_check.sh" ]
}

@test "wiki scheduling page describes a single design" {
  run grep -q "three competing" "$REPO_ROOT/docs/wiki/Scheduling-&-Automation.md"
  [ "$status" -eq 1 ]
  ! grep -q "linux-setup-audit" "$REPO_ROOT/docs/wiki/Scheduling-&-Automation.md"
}
