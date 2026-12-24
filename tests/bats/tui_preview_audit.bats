#!/usr/bin/env bats
# The TUI's preview and audit entries (scripts/linux-setup-ui.sh, roadmap
# #79 goal 3): plan shows the CLI's plan for a profile the user picks, without
# root; audit and audit-quick run provision-security.sh audit as root through
# sudo, as the CLI's audit and audit --quick do, with the output on the
# terminal while they run, and then say where the report is. The install
# entry, which shows the same plan before harden, is tested in
# tui_install_stack.bats.
#
# The tests drive a copy of the TUI with stand-ins (tui_stubs.bash); the CLI
# is the real one, its provision-security.sh a stand-in.

load tui_stubs

setup() {
  tui_setup
}

teardown() {
  tui_teardown
}

@test "the main menu offers plan, audit and audit-quick" {
  run_tui
  [ "$status" -eq 0 ]
  local menu
  menu="$(head -n 1 "$STUB_CALLS")"
  [[ "$menu" == *"[--menu]"* ]]
  [[ "$menu" == *"[plan]"* ]]
  [[ "$menu" == *"[audit]"* ]]
  [[ "$menu" == *"[audit-quick]"* ]]
}

@test "plan shows the CLI's plan for the picked profile in a box that scrolls, without root" {
  local profile
  for profile in desktop server minimal; do
    : > "$STUB_CALLS"
    rm -f "$STUB_BOXES"/*
    run_tui plan "$profile"
    [ "$status" -eq 0 ] || { echo "$profile: TUI exited $status: $output"; return 1; }
    # The CLI of the tree, started as a file, plans for that profile.
    grep -qxF "python3 [-I] [$TREE/backend/linux_setup_cli.py] [plan] [--profile] [$profile]" "$STUB_CALLS" \
      || { echo "$profile: no CLI call"; cat "$STUB_CALLS"; return 1; }
    grep -qxF "provision-security.sh [plan] [--profile] [$profile]" "$STUB_CALLS"
    # Nothing runs as root.
    run grep -c '^sudo ' "$STUB_CALLS"
    [ "$output" = 0 ]
    # The plan as the CLI prints it, in a text box.
    [ "$(box_title 0)" = "Preview of harden, profile $profile" ]
    grep -qxF "Profile: $profile" "$STUB_BOXES/0"
    grep -qF "[create] /etc/stand-in.conf" "$STUB_BOXES/0"
    grep -qF "Nothing has been changed yet." "$STUB_BOXES/0"
  done
}

@test "plan preselects the profile picked before" {
  run_tui plan server plan
  [ "$status" -eq 0 ]
  local menus
  menus="$(grep -F -- '[--menu]' "$STUB_CALLS")"
  # The main menu, the profile menu, the main menu, the profile menu.
  [ "$(sed -n 2p <<< "$menus" | grep -c -F -- '[--default-item] [desktop]')" -eq 1 ]
  [ "$(sed -n 4p <<< "$menus" | grep -c -F -- '[--default-item] [server]')" -eq 1 ]
}

@test "plan refuses an answer that is not one of the three profiles and runs nothing" {
  local value
  for value in "desktop; touch $STUB/pwned" "server x" "-p" "ser'ver" 'desktop"' '$(touch pwned)' "../server"; do
    : > "$STUB_CALLS"
    run_tui plan "$value"
    [ "$status" -eq 0 ] || { echo "'$value': TUI exited $status: $output"; return 1; }
    run grep -E '^(python3|provision-security\.sh|sudo) ' "$STUB_CALLS"
    [ "$status" -ne 0 ] || { echo "'$value': reached $output"; return 1; }
    grep -qF '[Not a profile]' "$STUB_CALLS" \
      || { echo "'$value': no refusal shown"; cat "$STUB_CALLS"; return 1; }
    [ ! -e "$STUB/pwned" ]
    [ ! -e "$TREE/scripts/pwned" ]
  done
}

@test "a preview that failed is shown as failed and the TUI goes on" {
  export STUB_PLAN_EXIT=4
  run_tui plan desktop
  [ "$status" -eq 0 ]
  [ "$(box_title 0)" = "Preview of harden, profile desktop (FAILED, exit code 1)" ]
  grep -qF "Preview failed: plan failed (rc=4)" "$STUB_BOXES/0"
  # Main menu, profile menu, main menu again.
  [ "$(grep -c -F -- '[--menu]' "$STUB_CALLS")" -eq 3 ]
}

@test "audit runs provision-security.sh audit as root through sudo after a yes" {
  run_tui audit yes
  [ "$status" -eq 0 ]
  grep -qxF "sudo [bash] [$TREE/scripts/provision-security.sh] [audit] [--profile] [desktop]" "$STUB_CALLS"
  grep -qxF "provision-security.sh [audit] [--profile] [desktop]" "$STUB_CALLS"
  [ "$(grep -c '^sudo ' "$STUB_CALLS")" -eq 1 ]
  # The output shows on the terminal while it runs.
  [[ "$output" == *"stand-in: running audit"* ]]
  [[ "$output" == *"stand-in: a line on standard error"* ]]
}

@test "audit-quick runs the audit with --quick" {
  run_tui audit-quick yes
  [ "$status" -eq 0 ]
  grep -qxF "sudo [bash] [$TREE/scripts/provision-security.sh] [audit] [--profile] [desktop] [--quick]" "$STUB_CALLS"
  [ "$(grep -c '^sudo ' "$STUB_CALLS")" -eq 1 ]
}

@test "the audits run with the profile picked under plan" {
  run_tui plan minimal audit yes audit-quick yes
  [ "$status" -eq 0 ]
  grep -qxF "sudo [bash] [$TREE/scripts/provision-security.sh] [audit] [--profile] [minimal]" "$STUB_CALLS"
  grep -qxF "sudo [bash] [$TREE/scripts/provision-security.sh] [audit] [--profile] [minimal] [--quick]" "$STUB_CALLS"
}

@test "audit and audit-quick run nothing when the answer is no" {
  local entry
  for entry in audit audit-quick; do
    : > "$STUB_CALLS"
    run_tui "$entry" no
    [ "$status" -eq 0 ]
    run grep -E '^(sudo|provision-security\.sh) ' "$STUB_CALLS"
    [ "$status" -ne 0 ] || { echo "$entry: ran $output"; return 1; }
  done
}

@test "the question before the audit says that it runs as root and changes no configuration" {
  run_tui audit no
  run grep -F -- '[--yesno]' "$STUB_CALLS"
  [ "$status" -eq 0 ]
  [[ "$output" == *"as root through sudo"* ]]
  [[ "$output" == *"changes no configuration"* ]]
  [[ "$output" == *"profile desktop"* ]]
}

@test "after the audit a box says how it ended, and then where the report is" {
  run_tui audit yes
  [ "$status" -eq 0 ]
  [ "$(box_title 0)" = "Full Audit: finished" ]
  [ "$(head -n 1 "$STUB_BOXES/0")" = "Finished: exit code 0." ]
  run grep -F -- '[--msgbox]' "$STUB_CALLS"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[Full Audit: the report]"* ]]
  [[ "$output" == *"Report: /home/stand-in/linux-setup-report/latest.md"* ]]
  [[ "$output" == *"JSON:   /var/log/linux-setup/provision-security_2026-12-24_120000.json"* ]]
}

@test "an audit that failed is shown as failed, names no report, and the TUI goes on" {
  export STUB_EXIT=3
  run_tui audit-quick yes
  [ "$status" -eq 0 ]
  [ "$(box_title 0)" = "Quick Audit (FAILED, exit code 3)" ]
  [[ "$(head -n 1 "$STUB_BOXES/0")" == "FAILED: exit code 3."* ]]
  run grep -F -- '[--msgbox]' "$STUB_CALLS"
  [ "$status" -eq 0 ]
  [[ "$output" == *"The run named no report"* ]]
  # Main menu, then the main menu again after the run.
  [ "$(grep -c -F -- '[--menu]' "$STUB_CALLS")" -eq 2 ]
}
