#!/usr/bin/env bats
# Tests for issue #131: shipped Falco rules must load on current Falco.
# Runs the real validator when falco is installed (skipped otherwise).

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}

@test "falco rules validate without errors on the installed Falco" {
  if ! command -v falco >/dev/null 2>&1; then
    skip "falco not installed"
  fi
  run falco --validate "$REPO_ROOT/security/config/falco_rules_local.yaml"
  [ "$status" -eq 0 ]
  [[ "$output" != *"Invalid"* ]]
}

@test "falco rules do not use removed fields (fd.dport) or deprecated evt.dir" {
  run grep -q "fd\.dport" "$REPO_ROOT/security/config/falco_rules_local.yaml"
  [ "$status" -eq 1 ]
  ! grep -q "evt\.dir" "$REPO_ROOT/security/config/falco_rules_local.yaml"
}
