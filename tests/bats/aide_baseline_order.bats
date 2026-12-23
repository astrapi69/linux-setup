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

@test "PIN: a first harden takes the baseline before the security-check timer is enabled" {
  run run_env bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  local init timer
  init="$(first_call '^aide .*--init')"
  timer="$(first_call '^systemctl enable --now security-check.timer')"
  [ -n "$init" ]
  [ -n "$timer" ]
  # PIN: the baseline comes before the later writes; the fix turns this.
  [ "$init" -lt "$timer" ]
}

@test "PIN: a later harden neither updates the baseline nor replaces the database" {
  echo old-baseline > "$DB"
  run run_env bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  # PIN: no renewal at the end of harden; the fix turns both assertions.
  run grep -e '^aide .*--update' "$CALLS"
  [ "$status" -ne 0 ]
  [ "$(cat "$DB")" = "old-baseline" ]
}

@test "PIN: install-aide.sh ignores a --renew argument and leaves an existing baseline" {
  echo old-baseline > "$DB"
  run run_env bash "$REPO_ROOT/scripts/install-aide.sh" --renew
  [ "$status" -eq 0 ]
  # PIN: the argument is not read today; the fix turns this.
  run grep -e '^aide .*--update' "$CALLS"
  [ "$status" -ne 0 ]
  [ "$(cat "$DB")" = "old-baseline" ]
}

@test "install-aide.sh without arguments initializes a missing baseline" {
  run run_env bash "$REPO_ROOT/scripts/install-aide.sh"
  [ "$status" -eq 0 ]
  grep -q -e '^aide .*--init' "$CALLS"
  [ "$(cat "$DB")" = "new-baseline" ]
}
