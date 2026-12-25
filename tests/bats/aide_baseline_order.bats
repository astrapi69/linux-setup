#!/usr/bin/env bats
# When harden takes the AIDE baseline, and what a later run does with it.
# The tuned aide.conf watches /etc and /usr (mtime and ctime); harden writes
# below both after the AIDE step (UFW, the D-Bus daemon, its polkit and bus
# files, /usr/local/lib/linux-setup, systemd units, the logrotate entry), so a
# baseline taken in the middle of harden is red by construction.
# Runs as root on the disposable CI runner with a stubbed PATH; skipped
# everywhere else, because harden installs below /usr/local/lib and /etc.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  DB="$STUB/aide.db"
  PRE_REPORT="$STUB/aide_pre_renew_report.json"
  ACTIVE_REPORT="$STUB/aide_report.json"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sshd sysctl curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # No venv and no pip install, but the real python3 for check-aide.sh.
  cat > "$STUB/python3" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = "-m" ] && exit 0
exec /usr/bin/python3 "$@"
EOF
  chmod +x "$STUB/python3"
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  # aide stub: --init and --update write the new database next to LS_AIDE_DB,
  # as the configured database_out does. AIDE_STUB_DIFFS=0 reports no
  # differences, AIDE_STUB_FAIL=1 fails with exit 18 (IO error) and writes none.
  cat > "$STUB/aide" <<EOF
#!/usr/bin/env bash
echo "aide \$*" >> "$CALLS"
report() {
  if [ "\${AIDE_STUB_DIFFS:-1}" = "1" ]; then
    printf 'AIDE found differences between database and filesystem!!\n  Added entries: 3\n  Removed entries: 0\n  Changed entries: 4\n'
    return 7
  fi
  printf 'AIDE found NO differences between database and filesystem!!\n'
  return 0
}
case " \$* " in
  *" --init "*) echo new-baseline > "\${LS_AIDE_DB}.new"; exit 0 ;;
  *" --update "*)
    if [ "\${AIDE_STUB_FAIL:-0}" = "1" ]; then exit 18; fi
    echo updated-baseline > "\${LS_AIDE_DB}.new"
    report
    exit \$?
    ;;
  *" --check "*) report; exit \$? ;;
  *) exit 0 ;;
esac
EOF
  chmod +x "$STUB/aide"
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  sudo rm -f /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
  sudo rm -f /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf
  sudo rm -f /etc/systemd/system/linux-setupd.service
  sudo rm -rf /usr/local/lib/linux-setup/backend
  sudo rm -rf /usr/local/lib/linux-setup/venv
  rm -rf "$STUB"
}

# The environment of every run: the stubs first in PATH, and every path that
# the AIDE scripts write to moved into the temp directory.
run_env() {
  sudo env PATH="$STUB:$PATH" LS_AIDE_DB="$DB" LS_AIDE_CONF="$STUB/aide.conf" \
    LS_AIDE_SYSTEM_REPORT="$ACTIVE_REPORT" LS_AIDE_PRE_RENEW_REPORT="$PRE_REPORT" \
    AIDE_STUB_DIFFS="${AIDE_STUB_DIFFS:-1}" AIDE_STUB_FAIL="${AIDE_STUB_FAIL:-0}" "$@"
}

# Line number of the first and of the last call that matches a pattern.
first_call() { grep -n -m1 -e "$1" "$CALLS" | cut -d: -f1; }
last_call() { grep -n -e "$1" "$CALLS" | tail -n 1 | cut -d: -f1; }

# Line number of the last systemctl call that changes something. Harden ends
# with the baseline check, which asks systemctl for the state of units after
# the AIDE step (list-unit-files, is-enabled, is-active in
# verify-security-json.sh, and show, with which its Falco alerts check finds
# the name of a running Falco unit; show prints properties, systemctl(1));
# those calls write nothing below the watched trees.
last_systemctl_change() {
  grep -n -e '^systemctl' "$CALLS" \
    | grep -v -E '^[0-9]+:systemctl (list-unit-files|is-enabled|is-active|show)( |$)' \
    | tail -n 1 | cut -d: -f1
}

# The run JSON of the provision-security.sh run in $output.
run_json() {
  echo "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1
}

@test "a first harden takes the baseline once, after the last step that writes below /etc and /usr" {
  run run_env bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  [ "$(grep -c -e '^aide .*--init' "$CALLS")" -eq 1 ]
  local init
  init="$(first_call '^aide .*--init')"
  [ -n "$init" ]
  # Every systemctl call of harden that changes something (the units, the
  # daemon, the timers, the services) and the property update of rkhunter
  # come before it; chkrootkit does not run in harden (issue #151).
  [ "$init" -gt "$(last_systemctl_change)" ]
  [ "$init" -gt "$(last_call '^rkhunter')" ]
  [ "$(cat "$DB")" = "new-baseline" ]
  run grep -e '^chkrootkit' "$CALLS"
  [ "$status" -ne 0 ]
}

@test "a later harden records the changes against the old baseline, then renews it at its end" {
  echo old-baseline > "$DB"
  run run_env bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  [ "$(grep -c -e '^aide .*--update' "$CALLS")" -eq 1 ]
  [ "$(grep -c -e '^aide .*--init' "$CALLS")" -eq 0 ]
  [ "$(first_call '^aide .*--update')" -gt "$(last_systemctl_change)" ]
  [ "$(cat "$DB")" = "updated-baseline" ]
  # What the check said against the old baseline stays in its own report, in
  # the finding shape of check-aide.sh.
  run jq -r '.findings[0].id' "$PRE_REPORT"
  [ "$output" = "aide.changes_detected" ]
  run jq -r '.findings[0].detail' "$PRE_REPORT"
  [ "$output" = "added: 3, removed: 0, changed: 4" ]
  # The report that verify reads no longer claims changes the baseline holds.
  run jq -r '.findings | length' "$ACTIVE_REPORT"
  [ "$output" = "0" ]
}

@test "the baseline check of a later harden runs after the renewal and does not report what it accepted" {
  echo old-baseline > "$DB"
  # What the weekly check left behind, in the shape check-aide.sh writes.
  cat > "$ACTIVE_REPORT" <<'EOF'
{
  "source": "aide",
  "findings": [
    {
      "id": "aide.changes_detected",
      "title": "AIDE found filesystem changes",
      "severity": "high",
      "status": "unfixed",
      "source": "aide",
      "detail": "added: 3, removed: 0, changed: 4"
    }
  ]
}
EOF
  run run_env bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  local json
  json="$(run_json)"
  [ -n "$json" ]
  # The baseline check ran (it is the step that reads the AIDE report) ...
  [ "$(last_call '^systemctl is-active')" -gt "$(first_call '^aide .*--update')" ]
  # ... and found the report the renewal had cleared.
  run sudo jq -r '[.findings[] | select(.id == "aide.changes_detected")] | length' "$json"
  [ "$output" = "0" ]
}

# The findings with the id aide.baseline_renewed in the run JSON of the
# provision-security.sh run in $output, as a JSON array.
renewal_findings() {
  local json
  json="$(run_json)"
  [ -n "$json" ] || return 1
  sudo jq -c '[.findings // [] | .[] | select(.id == "aide.baseline_renewed")]' "$json"
}

@test "a later harden records what its renewal accepted as a finding of the run" {
  echo old-baseline > "$DB"
  run run_env bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  local found
  found="$(renewal_findings)"
  [ "$(jq 'length' <<<"$found")" -eq 1 ]
  [ "$(jq -r '.[0].severity' <<<"$found")" = "info" ]
  [ "$(jq -r '.[0].status' <<<"$found")" = "ok" ]
  [ "$(jq -r '.[0].source' <<<"$found")" = "aide" ]
  [ "$(jq -r '.[0].detail' <<<"$found")" = "added: 3, removed: 0, changed: 4; recorded in $PRE_REPORT" ]
}

@test "a harden whose renewal found no change records no renewal finding" {
  echo old-baseline > "$DB"
  AIDE_STUB_DIFFS=0 run run_env bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  [ "$(cat "$DB")" = "updated-baseline" ]
  local found
  found="$(renewal_findings)"
  [ "$(jq 'length' <<<"$found")" -eq 0 ]
}

@test "a first harden records no renewal finding next to the report of an earlier renewal" {
  # No baseline yet, so this run takes one and renews nothing; the report of
  # a renewal long ago is still there and is not this run's.
  cat > "$PRE_REPORT" <<'EOF'
{
  "source": "aide",
  "findings": [
    {
      "id": "aide.changes_detected",
      "title": "AIDE found filesystem changes",
      "severity": "high",
      "status": "unfixed",
      "source": "aide",
      "detail": "added: 9, removed: 9, changed: 9"
    }
  ]
}
EOF
  run run_env bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  [ "$(cat "$DB")" = "new-baseline" ]
  local found
  found="$(renewal_findings)"
  [ "$(jq 'length' <<<"$found")" -eq 0 ]
}

@test "a renewal against an unchanged filesystem records no finding" {
  echo old-baseline > "$DB"
  AIDE_STUB_DIFFS=0 run run_env bash "$REPO_ROOT/scripts/install-aide.sh" --renew
  [ "$status" -eq 0 ]
  run jq -r '.findings | length' "$PRE_REPORT"
  [ "$output" = "0" ]
  [ "$(cat "$DB")" = "updated-baseline" ]
}

@test "install-aide.sh --renew installs nothing and renews with an explicit --config" {
  echo old-baseline > "$DB"
  run run_env bash "$REPO_ROOT/scripts/install-aide.sh" --renew
  [ "$status" -eq 0 ]
  run grep -e '^apt-get' -e '^systemctl' "$CALLS"
  [ "$status" -ne 0 ]
  grep -q -e "^aide --config $STUB/aide.conf --update" "$CALLS"
}

@test "install-aide.sh --renew without a baseline initializes one" {
  run run_env bash "$REPO_ROOT/scripts/install-aide.sh" --renew
  [ "$status" -eq 0 ]
  grep -q -e '^aide .*--init' "$CALLS"
  [ "$(cat "$DB")" = "new-baseline" ]
}

@test "a failed renewal keeps the old baseline and fails" {
  echo old-baseline > "$DB"
  AIDE_STUB_FAIL=1 run run_env bash "$REPO_ROOT/scripts/install-aide.sh" --renew
  [ "$status" -ne 0 ]
  [ "$(cat "$DB")" = "old-baseline" ]
  [ ! -e "$DB.new" ]
}

@test "install-aide.sh --no-baseline installs the timer but takes no baseline" {
  run run_env bash "$REPO_ROOT/scripts/install-aide.sh" --no-baseline
  [ "$status" -eq 0 ]
  run grep -e '^aide .*--init' -e '^aide .*--update' "$CALLS"
  [ "$status" -ne 0 ]
  [ ! -e "$DB" ]
  grep -q -e '^systemctl enable --now aide-check.timer' "$CALLS"
}

@test "install-aide.sh refuses an unknown option" {
  run run_env bash "$REPO_ROOT/scripts/install-aide.sh" --frobnicate
  [ "$status" -eq 2 ]
}

@test "install-aide.sh without arguments initializes a missing baseline" {
  run run_env bash "$REPO_ROOT/scripts/install-aide.sh"
  [ "$status" -eq 0 ]
  grep -q -e '^aide .*--init' "$CALLS"
  [ "$(cat "$DB")" = "new-baseline" ]
}
