#!/usr/bin/env bats
# When the end of harden renews the AIDE baseline, and how a renewal and an
# AIDE check keep apart (issue #151). A renewal accepts every change since
# the last baseline, so harden renews only when its own run changed
# something AIDE watches: a file or directory below the watched trees
# (LS_AIDE_WATCHED_TREES puts them into the temp directory), or a package
# (LS_DPKG_STATUS), or when there is no baseline yet. A renewal holds a lock
# (LS_AIDE_LOCK) that an AIDE check does not wait for.
# Runs as root on the disposable CI runner with a stubbed PATH; skipped
# everywhere else, because harden installs below /etc and /usr/local/lib.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  DB="$STUB/aide.db"
  WATCHED="$STUB/watched"
  mkdir -p "$WATCHED"
  touch "$WATCHED/file"
  DPKG_STATUS="$STUB/dpkg-status"
  touch -d '1 day ago' "$DPKG_STATUS"
  LOCK="$STUB/aide.lock"
  HOLDER=""
  local cmd
  for cmd in apt-get ufw systemctl rkhunter chkrootkit lynis curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # sshd -T prints a configuration that names no port, so the rule for SSH
  # is the OpenSSH profile and harden goes through the firewall step.
  printf '#!/usr/bin/env bash\necho "sshd $*" >> "%s"\nif [ "$1" = -T ]; then echo "permitrootlogin no"; fi\nexit 0\n' "$CALLS" > "$STUB/sshd"
  chmod +x "$STUB/sshd"
  # apt changes the package database when $STUB/change-package exists, and
  # sysctl a watched file when $STUB/change-watched exists: a change of
  # this run.
  cat > "$STUB/apt" <<EOF
#!/usr/bin/env bash
echo "apt \$*" >> "$CALLS"
if [ -e "$STUB/change-package" ]; then touch "$DPKG_STATUS"; fi
exit 0
EOF
  cat > "$STUB/sysctl" <<EOF
#!/usr/bin/env bash
echo "sysctl \$*" >> "$CALLS"
if [ -e "$STUB/change-watched" ]; then touch "$WATCHED/changed-by-the-run"; fi
exit 0
EOF
  # find fails for the search with -cnewer when $STUB/find-fails exists;
  # every other call is the real find.
  cat > "$STUB/find" <<EOF
#!/usr/bin/env bash
if [ -e "$STUB/find-fails" ]; then
  for arg in "\$@"; do
    if [ "\$arg" = "-cnewer" ]; then
      echo "find: cannot search" >&2
      exit 1
    fi
  done
fi
exec /usr/bin/find "\$@"
EOF
  chmod +x "$STUB/apt" "$STUB/sysctl" "$STUB/find"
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
  # aide: --init and --update write the new database next to LS_AIDE_DB, as
  # the configured database_out does; --update and --check report
  # differences.
  cat > "$STUB/aide" <<EOF
#!/usr/bin/env bash
echo "aide \$*" >> "$CALLS"
case " \$* " in
  *" --init "*) echo new-baseline > "\${LS_AIDE_DB}.new"; exit 0 ;;
  *" --update "*)
    echo updated-baseline > "\${LS_AIDE_DB}.new"
    printf 'AIDE found differences between database and filesystem!!\n  Added entries: 1\n  Removed entries: 0\n  Changed entries: 0\n'
    exit 1
    ;;
  *" --check "*)
    printf 'AIDE found differences between database and filesystem!!\n  Added entries: 1\n  Removed entries: 0\n  Changed entries: 0\n'
    exit 1
    ;;
  *) exit 0 ;;
esac
EOF
  chmod +x "$STUB/aide"
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  if [ -n "${HOLDER:-}" ]; then
    kill "$HOLDER" 2>/dev/null || true
    wait "$HOLDER" 2>/dev/null || true
  fi
  sudo rm -f /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
  sudo rm -f /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf
  sudo rm -f /etc/systemd/system/linux-setupd.service
  sudo rm -rf /usr/local/lib/linux-setup/backend
  sudo rm -rf /usr/local/lib/linux-setup/venv
  sudo rm -rf "$STUB"
}

# The environment of every run: the stubs first in PATH, and every path the
# AIDE steps read or write moved into the temp directory.
run_env() {
  sudo env PATH="$STUB:$PATH" LS_AIDE_DB="$DB" LS_AIDE_CONF="$STUB/aide.conf" \
    LS_AIDE_SYSTEM_REPORT="$STUB/aide_report.json" LS_AIDE_PRE_RENEW_REPORT="$STUB/aide_pre_renew_report.json" \
    LS_AIDE_WATCHED_TREES="$WATCHED" LS_DPKG_STATUS="$DPKG_STATUS" LS_AIDE_LOCK="$LOCK" \
    LS_AIDE_LOCK_WAIT="${LOCK_WAIT:-3600}" "$@"
}

harden() {
  run run_env bash "$REPO_ROOT/scripts/provision-security.sh" harden
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
}

# The number of calls that match the pattern $1.
calls() {
  grep -c -E "$1" "$CALLS" || true
}

# The findings of this harden run with the id $1, as a JSON array.
finding() {
  local json
  json="$(echo "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  sudo jq -c --arg id "$1" '[.findings // [] | .[] | select(.id == $id)]' "$json"
}

# Holds the lock for <seconds> in the background, as a renewal or a check
# does, and returns once it is held. The background process gets none of
# the test's output descriptors, which bats waits for.
hold_lock() {
  flock "$LOCK" sleep "$1" > /dev/null 2>&1 3>&- &
  HOLDER=$!
  local i
  for i in $(seq 1 100); do
    if ! flock -n "$LOCK" true; then
      return 0
    fi
    sleep 0.1
  done
  echo "the lock was not taken" >&2
  return 1
}

@test "a harden that changed nothing AIDE watches and no package keeps the baseline and says so" {
  echo old-baseline > "$DB"
  harden
  [ "$(calls '^aide .*--(update|init)')" -eq 0 ]
  [ "$(cat "$DB")" = "old-baseline" ]
  [[ "$output" == *"AIDE baseline renewal skipped: this run changed nothing below the trees AIDE watches and no package"* ]]
  [ "$(finding aide.baseline_kept | jq 'length')" -eq 1 ]
  [ "$(finding aide.baseline_kept | jq -r '.[0].severity + " " + .[0].status')" = "info ok" ]
  [ "$(finding aide.baseline_renewed | jq 'length')" -eq 0 ]
}

@test "a harden that changed a watched file renews the baseline once" {
  echo old-baseline > "$DB"
  touch "$STUB/change-watched"
  harden
  [ "$(calls '^aide .*--update')" -eq 1 ]
  [ "$(calls '^aide .*--init')" -eq 0 ]
  [ "$(cat "$DB")" = "updated-baseline" ]
  [[ "$output" == *"Taking the AIDE baseline: $WATCHED"*" changed in this run"* ]]
  [ "$(finding aide.baseline_kept | jq 'length')" -eq 0 ]
}

@test "a harden that changed a package renews the baseline once" {
  echo old-baseline > "$DB"
  touch "$STUB/change-package"
  harden
  [ "$(calls '^aide .*--update')" -eq 1 ]
  [ "$(cat "$DB")" = "updated-baseline" ]
  [[ "$output" == *"Taking the AIDE baseline: a package changed in this run"* ]]
}

@test "a harden without a baseline takes one" {
  harden
  [ "$(calls '^aide .*--init')" -eq 1 ]
  [ "$(calls '^aide .*--update')" -eq 0 ]
  [ "$(cat "$DB")" = "new-baseline" ]
  [[ "$output" == *"Taking the AIDE baseline: there is no baseline yet"* ]]
}

@test "a harden whose search for changes fails renews the baseline" {
  echo old-baseline > "$DB"
  touch "$STUB/find-fails"
  harden
  [ "$(calls '^aide .*--update')" -eq 1 ]
  [ "$(cat "$DB")" = "updated-baseline" ]
  [[ "$output" == *"the search for changes below $WATCHED failed"* ]]
}

@test "an AIDE check as root while the baseline is renewed does not run, says so and does not wait" {
  hold_lock 60
  run run_env timeout 30 bash "$REPO_ROOT/scripts/check-aide.sh" --json-out "$STUB/check.json"
  echo "$output"
  [ "$status" -eq 4 ]
  [[ "$output" == *"harden is renewing the AIDE baseline right now"* ]]
  [ "$(calls '^aide ')" -eq 0 ]
  [ ! -e "$STUB/check.json" ]
}

@test "a renewal waits for a running AIDE check, then renews" {
  echo old-baseline > "$DB"
  hold_lock 3
  run run_env bash "$REPO_ROOT/scripts/install-aide.sh" --renew
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"An AIDE check runs right now; the renewal waits for it to end"* ]]
  [ "$(calls '^aide .*--update')" -eq 1 ]
  [ "$(cat "$DB")" = "updated-baseline" ]
}

@test "a renewal that does not get the lock in time keeps the old baseline" {
  echo old-baseline > "$DB"
  hold_lock 60
  LOCK_WAIT=1
  run run_env bash "$REPO_ROOT/scripts/install-aide.sh" --renew
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"the AIDE check did not end within 1 seconds; the old baseline stays"* ]]
  [ "$(calls '^aide ')" -eq 0 ]
  [ "$(cat "$DB")" = "old-baseline" ]
}
