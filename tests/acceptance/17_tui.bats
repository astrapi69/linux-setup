#!/usr/bin/env bats
# AC-4.15, #78: every entry the capability matrix's TUI column names is in
# the TUI's menu, and its verify entry runs. The TUI as
# docs/wiki/Security-Verification.md starts it (bash scripts/linux-setup-ui.sh,
# whiptail and jq installed), driven through a pseudo terminal from Python's
# pty module (drive.py tui): read the menu, scrolled to its end, select
# verify by its tag (its place in the menu as the script lists it), Enter on
# the question, Enter on the result, Escape to quit. The menu counts as up
# when its title and its first tag are drawn; whether it draws its prompt
# as well is the open part AC-4.15 (prompt), see the README.

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  # The limit of each case in seconds (bats 1.8.0 and later); the TUI
  # driver waits 600 s at most for verify.
  export BATS_TEST_TIMEOUT=900
}

setup() {
  load helpers
  acceptance_guard
  acc_init
}

@test "AC-4.15: the TUI menu has every entry of the matrix's TUI column, and verify runs" {
  local entries=() e args=() mark="$ACC_DIR/state/tui.mark" report="$HOME/tmp/linux_setup_security_report.json"
  python3 -I "$ACC_DRIVE" matrix-entries --column tui > "$ACC_DIR/state/tui-entries"
  mapfile -t entries < "$ACC_DIR/state/tui-entries"
  echo "TUI entries of the matrix: ${entries[*]}"
  [ "${#entries[@]}" -gt 0 ]
  for e in "${entries[@]}"; do
    args+=(--entry "$e")
  done
  touch -- "$mark"
  run python3 -I "$ACC_DRIVE" tui --transcript "$ACC_DIR/logs/tui-transcript.txt" "${args[@]}"
  echo "$output"
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" > "$ACC_DIR/state/tui.json"
  acc_note "- TUI: $(jq -c . "$ACC_DIR/state/tui.json")"
  # The driver read the menu from the script and saw each of its tags drawn.
  jq -e '(.menu_tags | length > 0) and .tags_not_drawn == [] and .verify_index != null' "$ACC_DIR/state/tui.json"
  jq -e '.menu and .verify_confirm and .verify_done and .exit == 0' "$ACC_DIR/state/tui.json"
  jq -e '.entries | to_entries | all(.value)' "$ACC_DIR/state/tui.json"
  # verify wrote its report during the session.
  [ "$report" -nt "$mark" ]
  jq -e '.findings | type == "array"' "$report"
}
