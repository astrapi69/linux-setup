#!/usr/bin/env bats
# The TUI's settings and last-run entries (scripts/linux-setup-ui.sh,
# roadmap #79 goal 3):
# - settings lists the user settings through the CLI's config list and
#   changes a picked one through the CLI's config set; a value the CLI
#   refuses is shown as refused;
# - summary shows the last run as the CLI's latest reports it, read as root,
#   in the words the CLI prints after a run, and says so; verify-summary
#   shows the summary of the last verification JSON, as summary did before.
#
# The tests drive a copy of the TUI with stand-ins (tui_stubs.bash). The
# settings tests use the real CLI with $STUB/home as home, so the settings
# file is $STUB/home/.config/linux-setup/settings.json. The CLI's latest
# needs root (it creates and reads /var/log/linux-setup), so the last-run
# tests use the CLI stand-in (tui_cli_stand_in), which answers from
# $STUB/cli/latest.out, .err and .rc.

load tui_stubs

setup() {
  tui_setup
  SETTINGS="$STUB/home/.config/linux-setup/settings.json"
}

teardown() {
  tui_teardown
}

# main_menus: how often the main menu was shown.
main_menus() {
  grep -cF -- '[linux-setup TUI] [--menu]' "$STUB_CALLS"
}

# lacks <text> <file>: fails when a line of the file holds the text. A
# "! grep" in the middle of a test would not fail it: bash's errexit
# ignores a pipeline that starts with "!".
lacks() {
  if grep -qF -- "$1" "$2"; then
    echo "found in $2: $1"
    return 1
  fi
}

# latest_says <JSON>: the CLI's latest prints this.
latest_says() {
  tui_cli_stand_in
  printf '%s\n' "$1" > "$STUB/cli/latest.out"
}

LAST_AUDIT='{"ts": "2026-12-24T12:00:00+00:00", "state": {"ts": "2026-12-24T11:58:00+00:00", "mode": "audit", "profile": "server", "ok": true, "returncode": 0, "findings": [{"id": "ssh.password_auth_enabled", "title": "SSH allows password login", "severity": "high"}, {"id": "lynis.AUTH-9286", "title": "Password ageing not set", "severity": "low"}], "artifacts": {"report_md": "/home/stand-in/linux-setup-report/latest.md"}}}'

@test "the main menu offers summary, verify-summary and settings" {
  run_tui
  [ "$status" -eq 0 ]
  local menu
  menu="$(head -n 1 "$STUB_CALLS")"
  [[ "$menu" == *"[summary] [Summary of the last run (linux-setup latest, as root)]"* ]]
  [[ "$menu" == *"[verify-summary] [Summary of the last verification JSON (pretty)]"* ]]
  [[ "$menu" == *"[settings]"* ]]
}

@test "summary reads the last run as root through the CLI's latest" {
  latest_says "$LAST_AUDIT"
  run_tui summary
  [ "$status" -eq 0 ]
  grep -qxF "sudo [python3] [-I] [$TREE/backend/linux_setup_cli.py] [latest]" "$STUB_CALLS"
  grep -qxF "cli [latest]" "$STUB_CALLS"
}

@test "summary shows the last run in the words the CLI prints after a run, and says that it is the last run" {
  latest_says "$LAST_AUDIT"
  run_tui summary
  [ "$status" -eq 0 ]
  [ "$(box_title 0)" = "Last run" ]
  local applied expected
  applied="$(cd "$TREE" && "$REAL_PYTHON3" -I -c 'import json, sys; sys.path.insert(0, "."); from backend.core.texts import format_applied; print(format_applied(json.loads(sys.argv[1])["state"]))' "$LAST_AUDIT")"
  expected="$(printf "The last run, as the CLI's latest reports it (2026-12-24T11:58:00+00:00):\n\n%s" "$applied")"
  [ "$(cat "$STUB_BOXES/0")" = "$expected" ]
  grep -qxF "Mode: audit | Profile: server" "$STUB_BOXES/0"
  grep -qxF "  [HIGH] SSH allows password login" "$STUB_BOXES/0"
  [ "$(main_menus)" -eq 2 ]
}

@test "summary says that no run is recorded, in the CLI's words" {
  latest_says '{"ts": "2026-12-24T12:00:00+00:00", "state": null, "info": "No runs yet."}'
  run_tui summary
  [ "$status" -eq 0 ]
  [ "$(box_title 0)" = "Last run" ]
  [ "$(cat "$STUB_BOXES/0")" = "No runs yet." ]
}

@test "summary shows the error the CLI's latest reports" {
  latest_says '{"ts": "2026-12-24T12:00:00+00:00", "state": null, "error": "Failed to read state: stand-in"}'
  run_tui summary
  [ "$status" -eq 0 ]
  [ "$(cat "$STUB_BOXES/0")" = "Failed to read state: stand-in" ]
}

@test "summary shows the failure of the CLI and the main menu follows" {
  tui_cli_stand_in
  printf 'sudo: a password is required\n' > "$STUB/cli/latest.err"
  printf '1\n' > "$STUB/cli/latest.rc"
  run_tui summary
  [ "$status" -eq 0 ]
  [ "$(box_title 0)" = "Last run (FAILED, exit code 1)" ]
  grep -qxF "sudo: a password is required" "$STUB_BOXES/0"
  [ "$(main_menus)" -eq 2 ]
}

@test "summary says so when the CLI's answer is not readable, and the main menu follows" {
  latest_says 'not JSON'
  run_tui summary
  [ "$status" -eq 0 ]
  [ "$(box_title 0)" = "Last run (not readable)" ]
  [ "$(main_menus)" -eq 2 ]
}

@test "summary shows a hostile title of the last run as text and runs nothing of it" {
  latest_says '{"ts": "x", "state": {"ts": "x", "mode": "audit", "ok": false, "findings": [{"title": "$(touch '"$STUB"'/pwned) `touch '"$STUB"'/pwned2`; touch '"$STUB"'/pwned3", "severity": "high"}]}}'
  run_tui summary
  [ "$status" -eq 0 ]
  grep -qF "[HIGH] \$(touch $STUB/pwned)" "$STUB_BOXES/0"
  [ ! -e "$STUB/pwned" ]
  [ ! -e "$STUB/pwned2" ]
  [ ! -e "$STUB/pwned3" ]
}

@test "verify-summary shows the summary of the last verification JSON" {
  mkdir -p "$STUB/home/tmp"
  printf '%s\n' '{"os": "stand-in OS", "package_manager": "apt", "packages": {"missing": []}, "binaries": {"missing": []}, "services": {"running": [], "stopped": [], "not_installed": []}, "falco_rules_validation": "ok", "commands": {}}' > "$STUB/home/tmp/linux_setup_security_report.json"
  run_tui verify-summary
  [ "$status" -eq 0 ]
  local box
  box="$(grep -F -- '[Security Summary] [--msgbox]' "$STUB_CALLS")"
  [[ "$box" == *"OS: stand-in OS  |  PM: apt"* ]]
  grep -qF "Falco rules validation: ok" "$STUB_CALLS"
  lacks "[latest]" "$STUB_CALLS"
}

@test "verify-summary lists the missing packages and binaries and the services by state" {
  mkdir -p "$STUB/home/tmp"
  printf '%s\n' '{"os": "stand-in OS", "package_manager": "apt", "packages": {"missing": ["aide", "rkhunter"]}, "binaries": {"missing": ["falco"]}, "services": {"running": ["ufw", "fail2ban"], "stopped": ["auditd"], "not_installed": ["falco"]}, "falco_rules_validation": "skipped", "commands": {"install_packages": "sudo apt-get install -y aide rkhunter"}}' > "$STUB/home/tmp/linux_setup_security_report.json"
  printf '%s\n' verify-summary > "$STUB_ANSWERS"
  # Before the fix the summary's jq program called itself here, until jq
  # ran out of memory. timeout ends the test should such a call ever hang.
  run timeout 60 env HOME="$STUB/home" PATH="$STUB/bin:$PATH" bash "$TREE/scripts/linux-setup-ui.sh"
  [ "$status" -eq 0 ]
  grep -qF "Missing packages: aide rkhunter" "$STUB_CALLS"
  grep -qF "Missing binaries: falco" "$STUB_CALLS"
  grep -qF "Running services: ufw fail2ban" "$STUB_CALLS"
  grep -qF "Stopped services: auditd" "$STUB_CALLS"
  grep -qF "Not installed services: falco" "$STUB_CALLS"
  # The last line of the box text, followed in the call log by its size.
  grep -qF "sudo apt-get install -y aide rkhunter] [25] [100]" "$STUB_CALLS"
  lacks "Failed to parse JSON with jq." "$STUB_CALLS"
}

@test "verify-summary without a verification JSON says so" {
  run_tui verify-summary
  [ "$status" -eq 0 ]
  grep -qF "No JSON found at:" "$STUB_CALLS"
}

@test "settings lists the settings through the CLI's config list, not as root" {
  run_tui settings
  [ "$status" -eq 0 ]
  grep -qxF "python3 [-I] [$TREE/backend/linux_setup_cli.py] [config] [list]" "$STUB_CALLS"
  run grep -q '^sudo ' "$STUB_CALLS"
  [ "$status" -ne 0 ]
  local menu
  menu="$(grep -F -- '[Settings] [--menu]' "$STUB_CALLS")"
  [[ "$menu" == *'[profile.default] [= "desktop"]'* ]]
  [[ "$menu" == *'[gui.refresh_interval_sec] [= 60]'* ]]
  [[ "$menu" == *'[notifications.enabled] [= true]'* ]]
}

@test "settings offers the current value and changes it through the CLI's config set" {
  run_tui settings profile.default '"server"'
  [ "$status" -eq 0 ]
  local ask
  ask="$(grep -F -- '[--inputbox]' "$STUB_CALLS")"
  [[ "$ask" == *'[New value of profile.default, as JSON'*'[12] [90] ["desktop"]' ]]
  grep -qxF "python3 [-I] [$TREE/backend/linux_setup_cli.py] [config] [set] [--] [profile.default] [\"server\"]" "$STUB_CALLS"
  [ "$(box_title 0)" = "Setting changed" ]
  grep -qxF 'profile.default = "server"' "$STUB_BOXES/0"
  [ "$(jq -r '."profile.default"' "$SETTINGS")" = "server" ]
  [ "$(main_menus)" -eq 2 ]
}

@test "settings shows a value the CLI refuses as refused, with the CLI's reason, and changes nothing" {
  run_tui settings gui.refresh_interval_sec 1
  [ "$status" -eq 0 ]
  grep -qxF "python3 [-I] [$TREE/backend/linux_setup_cli.py] [config] [set] [--] [gui.refresh_interval_sec] [1]" "$STUB_CALLS"
  [ "$(box_title 0)" = "Setting refused (exit code 2)" ]
  local reason
  reason="$(HOME="$STUB/elsewhere" "$REAL_PYTHON3" -I "$TREE/backend/linux_setup_cli.py" config set gui.refresh_interval_sec 1 2>&1)" || true
  [ -n "$reason" ]
  [ "$(cat "$STUB_BOXES/0")" = "$reason" ]
  [ ! -e "$SETTINGS" ]
  [ "$(main_menus)" -eq 2 ]
}

@test "settings shows a failure of the CLI and the main menu follows" {
  # A file where the settings directory has to be: the CLI lists the
  # defaults, and its config set fails to save.
  : > "$STUB/home/.config"
  run_tui settings notifications.enabled false
  [ "$status" -eq 0 ]
  [ "$(box_title 0)" = "Settings (FAILED, exit code 1)" ]
  [ "$(main_menus)" -eq 2 ]
}

@test "settings shows the failure of the CLI's config list and the main menu follows" {
  tui_cli_stand_in
  printf 'stand-in: config list failed\n' > "$STUB/cli/config.err"
  printf '3\n' > "$STUB/cli/config.rc"
  run_tui settings
  [ "$status" -eq 0 ]
  [ "$(box_title 0)" = "Settings (FAILED, exit code 3)" ]
  grep -qxF "stand-in: config list failed" "$STUB_BOXES/0"
  [ "$(main_menus)" -eq 2 ]
}

@test "Cancel in the settings changes nothing and the main menu follows" {
  run_tui settings
  [ "$status" -eq 0 ]
  [ "$(main_menus)" -eq 2 ]
  lacks "[config] [set]" "$STUB_CALLS"
  run_tui settings profile.default
  [ "$status" -eq 0 ]
  [ "$(main_menus)" -eq 4 ]
  lacks "[config] [set]" "$STUB_CALLS"
  [ ! -e "$SETTINGS" ]
}

@test "settings refuses a key that is not one of the list and runs nothing with it" {
  local hostile
  for hostile in "profile.default; touch $STUB/pwned" "-x" "\$(touch $STUB/pwned)" "profile.default " "unknown.key"; do
    : > "$STUB_CALLS"
    run_tui settings "$hostile" '"server"'
    [ "$status" -eq 0 ]
    grep -qF -- "[Not a setting of the list] [--msgbox]" "$STUB_CALLS"
    lacks "[config] [set]" "$STUB_CALLS"
    lacks "[--inputbox]" "$STUB_CALLS"
  done
  [ ! -e "$STUB/pwned" ]
  [ ! -e "$SETTINGS" ]
}

@test "settings hands a hostile value to the CLI as one argument and runs nothing of it" {
  local hostile
  # "-h" and "--profile" bind the "--" before the key: without it the CLI
  # would take them as its options.
  for hostile in "desktop; touch $STUB/pwned" "\$(touch $STUB/pwned)" "\`touch $STUB/pwned\`" "\"server\" --x" "-h" "--profile"; do
    : > "$STUB_CALLS"
    rm -rf -- "$STUB_BOXES"
    mkdir -p "$STUB_BOXES"
    run_tui settings profile.default "$hostile"
    [ "$status" -eq 0 ]
    grep -qxF "python3 [-I] [$TREE/backend/linux_setup_cli.py] [config] [set] [--] [profile.default] [$hostile]" "$STUB_CALLS"
    [ "$(box_title 0)" = "Setting refused (exit code 2)" ]
    lacks "usage:" "$STUB_BOXES/0"
  done
  [ ! -e "$STUB/pwned" ]
  [ ! -e "$SETTINGS" ]
}
