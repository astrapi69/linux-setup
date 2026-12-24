#!/usr/bin/env bats
# The TUI's summary entry (scripts/linux-setup-ui.sh, roadmap #79 goal 3),
# as it is today: summary shows the summary of the last verification JSON,
# not the last run.
#
# The tests drive a copy of the TUI with stand-ins (tui_stubs.bash).

load tui_stubs

setup() {
  tui_setup
}

teardown() {
  tui_teardown
}

@test "pinned: summary shows the summary of the last verification JSON" {
  mkdir -p "$STUB/home/tmp"
  printf '%s\n' '{"os": "stand-in OS", "package_manager": "apt", "packages": {"missing": []}, "binaries": {"missing": []}, "services": {"running": [], "stopped": [], "not_installed": []}, "falco_rules_validation": "ok", "commands": {}}' > "$STUB/home/tmp/linux_setup_security_report.json"
  run_tui summary
  [ "$status" -eq 0 ]
  local box
  box="$(grep -F -- '[Security Summary] [--msgbox]' "$STUB_CALLS")"
  [[ "$box" == *"OS: stand-in OS  |  PM: apt"* ]]
  grep -qF "Falco rules validation: ok" "$STUB_CALLS"
  run grep -F -- "[latest]" "$STUB_CALLS"
  [ "$status" -ne 0 ]
}
