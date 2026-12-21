#!/usr/bin/env bats
# Tests for issue #78 part 2: TUI parity entries and capability matrix.
# Static pins, no root needed.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}

@test "TUI menu offers processes, compliance and rollback" {
  local tui="$REPO_ROOT/scripts/linux-setup-ui.sh"
  grep -q '"processes"' "$tui"
  grep -q '"compliance"' "$tui"
  grep -q '"rollback"' "$tui"
}

@test "TUI actions call the parity scripts" {
  local tui="$REPO_ROOT/scripts/linux-setup-ui.sh"
  grep -q "verify-processes.sh" "$tui"
  grep -q "compliance-scan.sh" "$tui"
  grep -q 'rollback.sh" --list' "$tui"
}

@test "wiki CLI reference has a capability matrix" {
  local wiki="$REPO_ROOT/docs/wiki/CLI-&-Script-Reference.md"
  grep -qi "capability matrix" "$wiki"
  grep -q "processes" "$wiki"
  grep -q "rollback" "$wiki"
  grep -q "compliance" "$wiki"
  grep -q "config" "$wiki"
}
