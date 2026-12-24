#!/usr/bin/env bats
# The TUI's targeted fix, AIDE check and backup entries
# (scripts/linux-setup-ui.sh, roadmap #79 goal 3):
# - fix offers the findings of the last run (the CLI's latest) that have an
#   automatic fix (backend/core/fixes.py), shows the CLI's consent text for
#   the picked one and, after a yes, has the CLI apply it as root;
# - aide runs check-aide.sh as root, as the GUI's AIDE Check does, and shows
#   how it ended, what it said and its findings;
# - rollback lists the config backups as root, restore puts one back onto
#   the file it was taken from through rollback.sh as root.
#
# The tests drive a copy of the TUI with stand-ins (tui_stubs.bash). The CLI
# is a stand-in that answers from $STUB/cli/<command>.out, .err and .rc,
# since its latest and fix need root; the rest of the backend, which gives
# the list of fixes and the consent text, is the real one. check-aide.sh is
# the real script with a stand-in for aide (AIDE_BIN), rollback.sh a
# stand-in.

load tui_stubs

setup() {
  tui_setup
  tui_cli_stand_in
  cp -a "$REPO_ROOT/scripts/check-aide.sh" "$TREE/scripts/check-aide.sh"

  # The stand-in for rollback.sh logs its arguments. --list prints
  # $STUB/backups.list; --restore prints $STUB/restore.out and exits with
  # $STUB/restore.rc (0 without).
  cat > "$TREE/scripts/rollback.sh" <<'EOF'
#!/usr/bin/env bash
{ printf 'rollback.sh'; printf ' [%s]' "$@"; printf '\n'; } >> "$STUB_CALLS"
case "$1" in
  --list) cat -- "$STUB/backups.list" ;;
  --restore)
    [ ! -e "$STUB/restore.out" ] || cat -- "$STUB/restore.out" >&2
    exit "$(cat -- "$STUB/restore.rc" 2>/dev/null || echo 0)"
    ;;
esac
EOF
  chmod +x "$TREE/scripts/rollback.sh"
  : > "$STUB/backups.list"
}

teardown() {
  tui_teardown
}

# last_run <findings JSON array>: the CLI's latest reports an audit with
# these findings.
last_run() {
  printf '{"ts": "2026-12-24T12:00:00+00:00", "state": {"mode": "audit", "ok": true, "findings": %s}}\n' "$1" > "$STUB/cli/latest.out"
}

THREE_FINDINGS='[
  {"id": "ssh.password_auth_enabled", "title": "SSH allows password login", "severity": "high", "status": "unfixed", "source": "ssh"},
  {"id": "lynis.AUTH-9286", "title": "Password ageing not set", "severity": "low", "status": "unfixed", "source": "lynis"},
  {"id": "firewall.disabled", "title": "UFW is not active", "severity": "high", "status": "unfixed", "source": "ufw"}
]'

@test "the main menu offers fix, aide, rollback and restore" {
  run_tui
  [ "$status" -eq 0 ]
  local menu
  menu="$(head -n 1 "$STUB_CALLS")"
  [[ "$menu" == *"[fix]"* ]]
  [[ "$menu" == *"[aide]"* ]]
  [[ "$menu" == *"[rollback]"* ]]
  [[ "$menu" == *"[restore]"* ]]
}

@test "fix reads the last run as root and offers only its findings that have an automatic fix" {
  last_run "$THREE_FINDINGS"
  run_tui fix
  [ "$status" -eq 0 ]
  grep -qxF "sudo [python3] [-I] [$TREE/backend/linux_setup_cli.py] [latest]" "$STUB_CALLS"
  local menu
  menu="$(grep -F -- '[Targeted fix] [--menu]' "$STUB_CALLS")"
  [[ "$menu" == *"[ssh.password_auth_enabled] [[high] SSH allows password login]"* ]]
  [[ "$menu" == *"[firewall.disabled] [[high] UFW is not active]"* ]]
  [[ "$menu" != *"lynis.AUTH-9286"* ]]
}

@test "fix shows the CLI's consent text for the picked finding, asks, then the CLI applies it as root" {
  last_run "$THREE_FINDINGS"
  printf 'Mode: fix | Profile: firewall.disabled\nStatus: ok\nFix: firewall.disabled\n' > "$STUB/cli/fix.out"
  run_tui fix firewall.disabled yes
  [ "$status" -eq 0 ]
  # The consent text is the backend's format_fix_plan, as the CLI prints it.
  [ "$(box_title 0)" = "Fix firewall.disabled: what it changes" ]
  local expected
  expected="$(cd "$TREE" && "$REAL_PYTHON3" -I -c 'import sys; sys.path.insert(0, "."); from backend.core.texts import format_fix_plan; print(format_fix_plan("firewall.disabled"))')"
  [ "$(cat "$STUB_BOXES/0")" = "$expected" ]
  grep -qF "Adds a UFW rule" "$STUB_BOXES/0"
  # The question comes after the box, the fix after the question.
  grep -qxF "sudo [python3] [-I] [$TREE/backend/linux_setup_cli.py] [fix] [firewall.disabled] [--yes]" "$STUB_CALLS"
  grep -qxF "cli [fix] [firewall.disabled] [--yes]" "$STUB_CALLS"
  [ "$(box_title 1)" = "Fix firewall.disabled: finished" ]
  grep -qxF "Status: ok" "$STUB_BOXES/1"
}

@test "fix runs nothing when the answer is no" {
  last_run "$THREE_FINDINGS"
  run_tui fix ssh.password_auth_enabled no
  [ "$status" -eq 0 ]
  run grep -F 'cli [fix]' "$STUB_CALLS"
  [ "$status" -ne 0 ]
}

@test "a fix the CLI reports as not applied is shown as failed and the TUI goes on" {
  last_run "$THREE_FINDINGS"
  printf 'Status: failed\nFix: ssh.password_auth_enabled\nError: the script did not report the fix as applied\n' > "$STUB/cli/fix.out"
  echo 1 > "$STUB/cli/fix.rc"
  run_tui fix ssh.password_auth_enabled yes
  [ "$status" -eq 0 ]
  [ "$(box_title 1)" = "Fix ssh.password_auth_enabled (FAILED, exit code 1)" ]
  grep -qF "Error: the script did not report the fix as applied" "$STUB_BOXES/1"
  # Main menu, fix menu, main menu again.
  [ "$(grep -c -F -- '[--menu]' "$STUB_CALLS")" -eq 3 ]
}

@test "fix refuses a pick that is not one of the findings it offered" {
  last_run "$THREE_FINDINGS"
  local value
  for value in "firewall.disabled; touch $STUB/pwned" "lynis.AUTH-9286" "--yes" "firewall.disabled'" ""; do
    : > "$STUB_CALLS"
    run_tui fix "$value" yes
    [ "$status" -eq 0 ] || { echo "'$value': TUI exited $status: $output"; return 1; }
    run grep -F 'cli [fix]' "$STUB_CALLS"
    [ "$status" -ne 0 ] || { echo "'$value': reached $output"; return 1; }
    grep -qF '[Not a finding of the list]' "$STUB_CALLS" \
      || { echo "'$value': no refusal"; cat "$STUB_CALLS"; return 1; }
    [ ! -e "$STUB/pwned" ]
  done
}

@test "titles and ids from the last run reach no shell and no option of whiptail" {
  last_run '[
    {"id": "firewall.disabled", "title": "--yesno $(touch pwned) ; touch pwned2 '"'"'q\" `touch pwned3`", "severity": "high"},
    {"id": "-x; touch pwned4", "title": "not fixable", "severity": "high"}
  ]'
  run_tui fix firewall.disabled no
  [ "$status" -eq 0 ]
  local menu
  menu="$(grep -F -- '[Targeted fix] [--menu]' "$STUB_CALLS")"
  [[ "$menu" == *'[firewall.disabled] [[high] --yesno $(touch pwned) ; touch pwned2 '"'"'q" `touch pwned3`]'* ]]
  [[ "$menu" != *"pwned4"* ]]
  run find "$STUB" "$TREE" -name 'pwned*'
  [ -z "$output" ]
}

@test "fix says when there is no run yet, and when the last run has nothing to fix" {
  printf '{"ts": "2026-12-24T12:00:00+00:00", "state": null, "info": "No runs yet."}\n' > "$STUB/cli/latest.out"
  run_tui fix
  [ "$status" -eq 0 ]
  grep -qF "No run recorded yet: run an audit first" "$STUB_CALLS"

  : > "$STUB_CALLS"
  last_run '[{"id": "lynis.AUTH-9286", "title": "Password ageing not set", "severity": "low"}]'
  run_tui fix
  [ "$status" -eq 0 ]
  grep -qF "The last run has no finding with an automatic fix." "$STUB_CALLS"
  grep -qF "firewall.disabled, lynis.KRNL-5830, ssh.password_auth_enabled" "$STUB_CALLS"
  run grep -F -- '[Targeted fix] [--menu]' "$STUB_CALLS"
  [ "$status" -ne 0 ]
}

@test "a latest that failed is shown as failed, offers nothing and the TUI goes on" {
  echo "Failed to read state: boom" > "$STUB/cli/latest.err"
  echo 1 > "$STUB/cli/latest.rc"
  run_tui fix
  [ "$status" -eq 0 ]
  [ "$(box_title 0)" = "Last run (FAILED, exit code 1)" ]
  grep -qF "boom" "$STUB_BOXES/0"
  [ "$(grep -c -F -- '[--menu]' "$STUB_CALLS")" -eq 2 ]
}

# aide_says <text>: the stand-in for aide prints the text and exits 1.
aide_says() {
  printf '%s\n' "$1" > "$STUB/aide.out"
  cat > "$STUB/bin/aide-stand-in" <<'EOF'
#!/usr/bin/env bash
{ printf 'aide'; printf ' [%s]' "$@"; printf '\n'; } >> "$STUB_CALLS"
cat -- "$STUB/aide.out"
exit 1
EOF
  chmod +x "$STUB/bin/aide-stand-in"
}

run_aide_tui() {
  printf '%s\n' "$@" > "$STUB_ANSWERS"
  run env AIDE_BIN="${AIDE_BIN:-$STUB/bin/aide-stand-in}" HOME="$STUB/home" PATH="$STUB/bin:$PATH" bash "$TREE/scripts/linux-setup-ui.sh"
}

@test "aide runs check-aide.sh as root with a report of its own and shows its findings" {
  aide_says "$(printf 'AIDE found differences between database and filesystem!!\nAdded entries: 2\nRemoved entries: 0\nChanged entries: 1')"
  run_aide_tui aide yes
  [ "$status" -eq 0 ]
  # As root: a bash that runs check-aide.sh (the next test binds where it
  # writes the report).
  grep -qE "^sudo \[bash\] \[-c\] \[.*\] \[_\] \[$TREE/scripts/check-aide.sh\]$" "$STUB_CALLS"
  [ "$(box_title 0)" = "AIDE Check: findings" ]
  grep -qF "[HIGH] AIDE found filesystem changes (aide.changes_detected)" "$STUB_BOXES/0"
  grep -qF "added: 2, removed: 0, changed: 1" "$STUB_BOXES/0"
}

@test "aide: root writes the report where only root can write, and the TUI reads it from root's output" {
  aide_says "$(printf 'AIDE found differences between database and filesystem!!\nAdded entries: 2\nRemoved entries: 0\nChanged entries: 1')"
  # A stand-in around the real check-aide.sh logs the arguments it gets.
  mv "$TREE/scripts/check-aide.sh" "$TREE/scripts/check-aide-real.sh"
  cat > "$TREE/scripts/check-aide.sh" <<'EOF'
#!/usr/bin/env bash
{ printf 'check-aide.sh'; printf ' [%s]' "$@"; printf '\n'; } >> "$STUB_CALLS"
exec bash "$(dirname -- "${BASH_SOURCE[0]}")/check-aide-real.sh" "$@"
EOF
  # The directories the TUI makes for itself are below $STUB/usertmp.
  mkdir -p "$STUB/usertmp"
  export TMPDIR="$STUB/usertmp"
  run_aide_tui aide yes
  [ "$status" -eq 0 ]
  local logged report
  logged="$(grep '^check-aide.sh ' "$STUB_CALLS")"
  [[ "$logged" == *"[--json-out] ["* ]]
  report="$(sed -E 's/.*\[--json-out\] \[([^]]*)\].*/\1/' <<< "$logged")"
  echo "the report path check-aide.sh got: $report"
  # Not below a directory of the user's: the TUI's work directories and the
  # home are below $STUB.
  [[ "$report" != "$STUB"/* ]]
  # The directory made for the report is gone after the run.
  [ ! -e "$(dirname -- "$report")" ]
  # The findings still reach the box.
  [ "$(box_title 0)" = "AIDE Check: findings" ]
  grep -qF "[HIGH] AIDE found filesystem changes (aide.changes_detected)" "$STUB_BOXES/0"
}

@test "aide without a baseline shows the message AIDE gave" {
  aide_says "Couldn't open file /var/lib/aide/aide.db for reading"
  run_aide_tui aide yes
  [ "$status" -eq 0 ]
  grep -qF "(aide.check_failed)" "$STUB_BOXES/0"
  grep -qF "Couldn't open file /var/lib/aide/aide.db for reading" "$STUB_BOXES/0"
}

@test "aide without AIDE installed shows what check-aide.sh says" {
  AIDE_BIN="$STUB/no-such-aide" run_aide_tui aide yes
  [ "$status" -eq 0 ]
  [ "$(box_title 0)" = "AIDE Check: AIDE is not installed" ]
  grep -qF "aide not found; install it with scripts/install-aide.sh" "$STUB_BOXES/0"
}

@test "aide with no differences says so" {
  aide_says "AIDE found NO differences between database and filesystem. Looks okay!!"
  run_aide_tui aide yes
  [ "$status" -eq 0 ]
  [ "$(box_title 0)" = "AIDE Check: no differences" ]
  grep -qxF "  none" "$STUB_BOXES/0"
}

@test "aide runs nothing when the answer is no" {
  aide_says "unused"
  run_aide_tui aide no
  [ "$status" -eq 0 ]
  run grep -E '^(sudo|aide) ' "$STUB_CALLS"
  [ "$status" -ne 0 ]
}

@test "rollback lists the backups through rollback.sh --list as root" {
  printf 'sshd_config_2026-01-01_070000\n' > "$STUB/backups.list"
  run_tui rollback
  [ "$status" -eq 0 ]
  grep -qxF "sudo [bash] [$TREE/scripts/rollback.sh] [--list]" "$STUB_CALLS"
  [ "$(box_title 0)" = "Config Backups" ]
  grep -qxF "sshd_config_2026-01-01_070000" "$STUB_BOXES/0"
}

@test "restore offers each backup with the file it goes back to" {
  printf '%s\n' sshd_config_2026-01-01_070000 99-linux-setup.conf_2026-01-02_080000 unrelated_2026-01-01_070000 > "$STUB/backups.list"
  run_tui restore
  [ "$status" -eq 0 ]
  grep -qxF "sudo [bash] [$TREE/scripts/rollback.sh] [--list]" "$STUB_CALLS"
  local menu
  menu="$(grep -F -- '[Restore a config backup] [--menu]' "$STUB_CALLS")"
  [[ "$menu" == *"[sshd_config_2026-01-01_070000] [back to /etc/ssh/sshd_config]"* ]]
  [[ "$menu" == *"[99-linux-setup.conf_2026-01-02_080000] [back to /etc/sysctl.d/99-linux-setup.conf]"* ]]
  [[ "$menu" != *"unrelated"* ]]
}

@test "restore runs rollback.sh --restore as root with the picked backup and its file after a yes" {
  printf '%s\n' sshd_config_2026-01-01_070000 > "$STUB/backups.list"
  echo "Restored /var/backups/linux-setup/sshd_config_2026-01-01_070000 -> /etc/ssh/sshd_config" > "$STUB/restore.out"
  run_tui restore sshd_config_2026-01-01_070000 yes
  [ "$status" -eq 0 ]
  grep -qxF "sudo [bash] [$TREE/scripts/rollback.sh] [--restore] [sshd_config_2026-01-01_070000] [/etc/ssh/sshd_config]" "$STUB_CALLS"
  run grep -F -- '[--yesno]' "$STUB_CALLS"
  [[ "$output" == *"sshd_config_2026-01-01_070000"* ]]
  [[ "$output" == *"/etc/ssh/sshd_config"* ]]
  [ "$(box_title 0)" = "Restore: done" ]
  grep -qF "Restored /var/backups/linux-setup/sshd_config_2026-01-01_070000 -> /etc/ssh/sshd_config" "$STUB_BOXES/0"
}

@test "restore runs nothing when the answer is no" {
  printf '%s\n' sshd_config_2026-01-01_070000 > "$STUB/backups.list"
  run_tui restore sshd_config_2026-01-01_070000 no
  [ "$status" -eq 0 ]
  run grep -F -- '[--restore]' "$STUB_CALLS"
  [ "$status" -ne 0 ]
}

@test "what rollback.sh refuses is shown as refused, and the TUI goes on" {
  printf '%s\n' sshd_config_2026-01-01_070000 > "$STUB/backups.list"
  echo "Restore refused: the backup was not taken of /etc/ssh/sshd_config (backup x, target y)" > "$STUB/restore.out"
  echo 2 > "$STUB/restore.rc"
  run_tui restore sshd_config_2026-01-01_070000 yes
  [ "$status" -eq 0 ]
  [ "$(box_title 0)" = "Restore refused (exit code 2)" ]
  grep -qF "Restore refused: the backup was not taken of /etc/ssh/sshd_config" "$STUB_BOXES/0"
  [ "$(grep -c -F -- '[--menu]' "$STUB_CALLS")" -eq 3 ]
}

@test "a backup name with a space, a semicolon and quotes reaches rollback.sh as one argument" {
  local name="sshd_config_2026-01-01_070000; touch $STUB/pwned 'q\" \$(touch $STUB/pwned2)"
  printf '%s\n' "$name" > "$STUB/backups.list"
  run_tui restore "$name" yes
  [ "$status" -eq 0 ]
  grep -qxF "rollback.sh [--restore] [$name] [/etc/ssh/sshd_config]" "$STUB_CALLS"
  [ ! -e "$STUB/pwned" ]
  [ ! -e "$STUB/pwned2" ]
}

@test "restore refuses a pick that is not a backup of the list" {
  printf '%s\n' sshd_config_2026-01-01_070000 > "$STUB/backups.list"
  local value
  for value in "sshd_config_2026-01-01_070000; touch $STUB/pwned" "-rf" "../sshd_config_2026-01-01_070000" "sshd_config_2026-01-01_070001"; do
    : > "$STUB_CALLS"
    run_tui restore "$value" yes
    [ "$status" -eq 0 ] || { echo "'$value': TUI exited $status: $output"; return 1; }
    run grep -F -- '[--restore]' "$STUB_CALLS"
    [ "$status" -ne 0 ] || { echo "'$value': reached $output"; return 1; }
    grep -qF '[Not a backup of the list]' "$STUB_CALLS"
    [ ! -e "$STUB/pwned" ]
  done
}

@test "restore without a backup it can put back shows what the list said" {
  printf '%s\n' "No backups yet (/var/backups/linux-setup does not exist)." > "$STUB/backups.list"
  run_tui restore
  [ "$status" -eq 0 ]
  grep -qF "No backup of the list goes back onto a file linux-setup backs up." "$STUB_BOXES/0"
  grep -qF "No backups yet (/var/backups/linux-setup does not exist)." "$STUB_BOXES/0"
  run grep -F -- '[Restore a config backup] [--menu]' "$STUB_CALLS"
  [ "$status" -ne 0 ]
}
