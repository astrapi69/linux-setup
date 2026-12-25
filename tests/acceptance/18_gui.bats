#!/usr/bin/env bats
# Phase 4, the GUI (#86, #88, #78) as a normal user on an Xvfb started for
# this file only (DISPLAY set on each call, its socket checked first, its
# pid from $!, stopped at the end). Installed and started as
# docs/wiki/Quick-Start.md writes it: poetry install --with gui, poetry run
# linux-setup-gui. Driven through its own Qt objects by drive.py gui, which
# runs the same entry point (gui.app.main) and clicks with Qt's own calls.
# The runner's user has no authorization here: what the read methods show
# without it is not asserted (it changes with polkit's read action).
# AC-4.10: it starts and its main window appears.
# AC-4.11: each GUI control the capability matrix names is in the window
#   (Apply Fix, shown per finding, needs the authorized run of AC-4.14).
# AC-4.13: the Settings dialog writes a value linux-setup config get reads.
# AC-4.12 (consent) needs the read authorization for its preview since
# #213, so it runs with authorization in 19_gui_authorized.bats, as AC-4.14
# does.

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  acc_xvfb_start
  # The limit of each case in seconds (bats 1.8.0 and later): poetry
  # install --with gui downloads Qt.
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
}

@test "AC-4.10: poetry install --with gui, then linux-setup-gui starts and its main window appears" {
  local rc=0 pid
  (cd "$REPO_ROOT" && timeout --kill-after=60 "$ACC_LIMIT_AUDIT" poetry install --with gui) \
    > "$ACC_DIR/logs/poetry-install-gui.log" 2>&1 || rc=$?
  tail -n 20 "$ACC_DIR/logs/poetry-install-gui.log"
  [ "$rc" -eq 0 ]
  [ -S /tmp/.X11-unix/X99 ]
  # The entry point as written: it is still running after 15 seconds.
  (cd "$REPO_ROOT" && DISPLAY=:99 exec poetry run linux-setup-gui) > "$ACC_DIR/logs/gui-start.log" 2>&1 3>&- &
  pid=$!
  sleep 15
  cat "$ACC_DIR/logs/gui-start.log"
  kill -0 "$pid"
  kill "$pid"
  wait "$pid" || true
  # Driven: the main window and the Settings dialog.
  rc=0
  # The driver ends itself after 300 s (--timeout); timeout(1) ends it
  # should its event loop no longer run.
  (cd "$REPO_ROOT" && DISPLAY=:99 timeout --kill-after=30 600 poetry run python -I tests/acceptance/drive.py gui --scenario basic \
    --out "$ACC_DIR/state/gui-basic.json") > "$ACC_DIR/logs/gui-basic.log" 2>&1 || rc=$?
  cat "$ACC_DIR/logs/gui-basic.log"
  cat "$ACC_DIR/state/gui-basic.json"
  [ "$rc" -eq 0 ]
  jq -e '.window_title == "Linux Setup \u2013 Security Dashboard" and .window_class == "MainWindow"' "$ACC_DIR/state/gui-basic.json"
  acc_note "- GUI on start without authorization: $(jq -r '.status_on_start' "$ACC_DIR/state/gui-basic.json")"
}

@test "AC-4.11: each GUI control the capability matrix names is in the main window" {
  local c missing=0
  python3 -I "$ACC_DRIVE" matrix-entries --column gui > "$ACC_DIR/state/gui-controls"
  while IFS= read -r c; do
    # Lower-case items say when something happens (shown before Apply,
    # loads on start); Apply Fix is shown per finding (the authorized run
    # of AC-4.14).
    [[ "$c" =~ ^[A-Z] ]] || continue
    [ "$c" != "Apply Fix" ] || continue
    if ! jq -e --arg c "$c" '.buttons | index($c) != null' "$ACC_DIR/state/gui-basic.json" > /dev/null; then
      echo "no control $c" >&2
      missing=$((missing + 1))
    fi
  done < "$ACC_DIR/state/gui-controls"
  jq -c '.buttons' "$ACC_DIR/state/gui-basic.json"
  # What the matrix says a dialog holds ("Settings dialog: Default profile")
  # is a field of the Settings dialog, which the basic run opened.
  local field
  python3 -I "$ACC_DRIVE" matrix-entries --column gui-fields > "$ACC_DIR/state/gui-fields"
  while IFS=$'\t' read -r c field; do
    if [ "$c" != "Settings" ]; then
      echo "the matrix names a field of $c, a dialog the run did not open" >&2
      missing=$((missing + 1))
    elif ! jq -e --arg f "$field" '.settings_labels | index($f) != null' "$ACC_DIR/state/gui-basic.json" > /dev/null; then
      echo "no field $field in the Settings dialog" >&2
      missing=$((missing + 1))
    fi
  done < "$ACC_DIR/state/gui-fields"
  jq -c '.settings_labels' "$ACC_DIR/state/gui-basic.json"
  [ "$missing" -eq 0 ]
}

@test "AC-4.13: the Settings dialog writes a value that linux-setup config get then reads" {
  jq -c '{errors, message_boxes, steps}' "$ACC_DIR/state/gui-basic.json"
  jq -e '.errors == []' "$ACC_DIR/state/gui-basic.json"
  jq -e '.settings_saved == true and .settings_set == 137' "$ACC_DIR/state/gui-basic.json"
  [ "$(cd "$REPO_ROOT" && poetry run linux-setup config get gui.refresh_interval_sec)" = 137 ]
}
