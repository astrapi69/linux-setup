#!/usr/bin/env bats
# AC-4.14, one way through the GUI with authorization (#86, #62). The run
# writes a polkit rules file under RUNNER_TEMP that lets the runner's user
# use the product's actions, with the action ids read from the installed
# policy file (drive.py polkit-rule), installs it, and checks it with
# pkcheck. Then the GUI shows the last run's state on start, and a quick
# audit started from it ends in a report the GUI shows; with the firewall
# off before, the report has a fixable finding and its Apply Fix control
# (AC-4.11, the control shown per finding). The rules file is removed at
# the end. Never a file in the repository.

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  acc_xvfb_start
  # The limit of each case in seconds (bats 1.8.0 and later); the GUI
  # driver ends itself after 1200 s.
  export BATS_TEST_TIMEOUT=1800
}

setup() {
  load helpers
  acceptance_guard
  acc_init
}

teardown_file() {
  load helpers
  acceptance_guard
  acc_init
  acc_xvfb_stop
  sudo rm -f /etc/polkit-1/rules.d/49-linux-setup-acceptance.rules
  sudo ufw --force enable > /dev/null || true
}

@test "AC-4.14: with authorization the GUI shows the last run on start, and a quick audit started there ends in its report" {
  local rule="$ACC_DIR/state/49-linux-setup-acceptance.rules" policy=/usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
  local id rc=0 before
  python3 -I "$ACC_DRIVE" polkit-rule --policy "$policy" --user "$(id -un)" --out "$rule" > "$ACC_DIR/state/polkit-ids"
  cat "$rule"
  sudo install -m 0644 -o root -g root "$rule" /etc/polkit-1/rules.d/49-linux-setup-acceptance.rules
  sleep 2
  while IFS= read -r id; do
    pkcheck --action-id "$id" --process $$
  done < "$ACC_DIR/state/polkit-ids"
  sudo ufw disable
  before="$(mktemp)"
  acc_run_names "$before"
  (cd "$REPO_ROOT" && DISPLAY=:99 timeout --kill-after=30 1500 poetry run python -I tests/acceptance/drive.py gui --scenario authorized \
    --timeout 1200 --out "$ACC_DIR/state/gui-authorized.json") > "$ACC_DIR/logs/gui-authorized.log" 2>&1 || rc=$?
  cat "$ACC_DIR/logs/gui-authorized.log"
  cat "$ACC_DIR/state/gui-authorized.json"
  [ "$rc" -eq 0 ]
  jq -e '.errors == []' "$ACC_DIR/state/gui-authorized.json"
  acc_note "- GUI with authorization, on start: $(jq -r '.status_on_start' "$ACC_DIR/state/gui-authorized.json")"
  acc_note "- GUI with authorization, after Run Quick Audit: $(jq -r '.status_after_audit' "$ACC_DIR/state/gui-authorized.json")"
  jq -e '.status_on_start | contains("Last run:")' "$ACC_DIR/state/gui-authorized.json"
  jq -e '.status_after_audit | contains("Last run:") and contains("audit")' "$ACC_DIR/state/gui-authorized.json"
  # The audit the GUI started is a run of its own.
  acc_new_run "$before" > "$ACC_DIR/state/gui-audit.json.path"
  sudo jq -e '.mode == "audit"' "$(cat "$ACC_DIR/state/gui-audit.json.path")"
  jq -e '.buttons_after_audit | index("Apply Fix") != null' "$ACC_DIR/state/gui-authorized.json"
}
