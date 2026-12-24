#!/usr/bin/env bats
# Which setup steps of harden run on a repeated harden, and where the
# scanners run (issue #151). The principle of the issue: a security check
# always runs fresh; a setup step may be skipped when its effect is already
# there.
# - apt update: the package lists are as old as apt's update-success-stamp
#   when it exists (touched by APT::Update::Post-Invoke-Success in
#   /etc/apt/apt.conf.d/15update-stamp of update-notifier-common), else as
#   the newest file in the lists directory; no lists at all are not fresh.
#   The AIDE installer, which harden calls for a profile with AIDE, runs
#   apt-get update every time (PIN).
# - rkhunter --propupd: dpkg rewrites its status file on every package
#   change; the property database rkhunter.dat is renewed when it is older,
#   or when there is none.
# - Lynis and chkrootkit: a harden run never scans; an audit runs both, a
#   quick audit leaves chkrootkit out.
# Runs as root on the disposable CI runner with a stubbed PATH; skipped
# everywhere else, because harden installs below /etc and /usr/local/lib.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt-get ufw systemctl rkhunter chkrootkit lynis sshd sysctl curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # apt: "install" fails as many times as $STUB/apt.install.failures says,
  # with apt's message for a package the lists do not know and its exit
  # code for an error (apt-get(8), DIAGNOSTICS: 100).
  cat > "$STUB/apt" <<EOF
#!/usr/bin/env bash
echo "apt \$*" >> "$CALLS"
if [ "\$1" = "install" ] && [ -s "$STUB/apt.install.failures" ]; then
  left="\$(cat "$STUB/apt.install.failures")"
  if [ "\$left" -gt 0 ]; then
    echo "\$((left - 1))" > "$STUB/apt.install.failures"
    echo "E: Unable to locate package lynis" >&2
    exit 100
  fi
fi
exit 0
EOF
  chmod +x "$STUB/apt"
  # timeout: logs its arguments, then the real one runs the command.
  cat > "$STUB/timeout" <<EOF
#!/usr/bin/env bash
echo "timeout \$*" >> "$CALLS"
exec /usr/bin/timeout "\$@"
EOF
  chmod +x "$STUB/timeout"
  # No venv and no pip install, but the real python3 for everything else.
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

  # Stand-ins for the baseline check and the process check: they log their
  # call and report no findings, in the shape of the real scripts.
  local check
  for check in verify-baseline verify-processes; do
    cat > "$STUB/$check.sh" <<EOF
#!/usr/bin/env bash
echo "$check \$*" >> "$CALLS"
out=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in --json-out) out="\$2"; shift 2 ;; *) shift ;; esac
done
printf '{"findings":[]}\n' > "\$out"
exit 0
EOF
    chmod +x "$STUB/$check.sh"
  done

  # The files whose age decides, all in the temp directory. The lists
  # directory holds apt's lock file, fresh, which is no list.
  STAMP="$STUB/update-success-stamp"
  LISTS="$STUB/lists"
  mkdir -p "$LISTS/partial"
  touch "$LISTS/lock"
  RK_DAT="$STUB/rkhunter.dat"
  DPKG_STATUS="$STUB/dpkg-status"
  touch -d '1 day ago' "$DPKG_STATUS"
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

# Runs provision-security.sh with the stubs and the seams, and leaves the
# path of that run's JSON in $RUN_JSON, taken from the run's own output.
# LIMIT, when set, is the age limit of the package lists in seconds.
provision() {
  run sudo env PATH="$STUB:$PATH" \
    LS_APT_UPDATE_STAMP="$STAMP" LS_APT_LISTS_DIR="$LISTS" LS_APT_LISTS_MAX_AGE="${LIMIT:-}" \
    LS_RKHUNTER_DAT="$RK_DAT" LS_DPKG_STATUS="$DPKG_STATUS" \
    LS_VERIFY_BASELINE="$STUB/verify-baseline.sh" LS_VERIFY_PROCESSES="$STUB/verify-processes.sh" \
    bash "$REPO_ROOT/scripts/provision-security.sh" "$@"
  RUN_JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
}

# The minimal profile: no Falco and no AIDE, whose installers run apt-get
# themselves.
harden() {
  provision harden --profile minimal
}

# The calls of apt update and apt install, in their order, as one line.
apt_sequence() {
  grep -E '^apt (update|install)( |$)' "$CALLS" | cut -d' ' -f2 | paste -sd' ' -
}

# The number of calls that match the pattern $1.
calls() {
  grep -c -E "$1" "$CALLS" || true
}

# The findings of this run with the id $1, as a JSON array.
finding() {
  sudo jq -c --arg id "$1" '[.findings // [] | .[] | select(.id == $id)]' "$RUN_JSON"
}

# --- apt update

@test "harden with an update stamp one hour old" {
  touch -d '1 hour ago' "$STAMP"
  touch -d '10 days ago' "$LISTS/deb.example.org_dists_stable_InRelease"
  harden
  [ "$status" -eq 0 ]
  [ "$(apt_sequence)" = "install" ]
  [[ "$output" == *"apt update skipped: the package lists are 60 minutes old"* ]]
}

@test "harden with an update stamp seven hours old next to a list of now" {
  touch -d '7 hours ago' "$STAMP"
  touch "$LISTS/deb.example.org_dists_stable_InRelease"
  harden
  [ "$status" -eq 0 ]
  [ "$(apt_sequence)" = "update install" ]
}

@test "harden without an update stamp, with a list seven hours old and a fresh lock" {
  touch -d '7 hours ago' "$LISTS/deb.example.org_dists_stable_InRelease"
  harden
  [ "$status" -eq 0 ]
  [ "$(apt_sequence)" = "update install" ]
}

@test "harden without an update stamp, with a list one hour old" {
  touch -d '10 days ago' "$LISTS/deb.example.org_dists_oldstable_InRelease"
  touch -d '1 hour ago' "$LISTS/deb.example.org_dists_stable_InRelease"
  harden
  [ "$status" -eq 0 ]
  [ "$(apt_sequence)" = "install" ]
}

@test "harden without an update stamp and without lists" {
  harden
  [ "$status" -eq 0 ]
  [ "$(apt_sequence)" = "update install" ]
}

@test "harden with an update stamp from the future" {
  touch -d '+1 hour' "$STAMP"
  harden
  [ "$status" -eq 0 ]
  [ "$(apt_sequence)" = "update install" ]
}

@test "harden with an update stamp two hours old, against a limit of one and of three hours" {
  touch -d '2 hours ago' "$STAMP"
  local limit expected said
  for limit in 3600 10800; do
    : > "$CALLS"
    LIMIT="$limit" harden
    [ "$status" -eq 0 ]
    case "$limit" in
      3600)
        expected="update install"
        said="apt update runs: the package lists are 120 minutes old, the limit is 1 hour"
        ;;
      10800)
        expected="install"
        said="apt update skipped: the package lists are 120 minutes old, the limit is 3 hours"
        ;;
    esac
    echo "limit $limit: $(apt_sequence)"
    [ "$(apt_sequence)" = "$expected" ]
    [[ "$output" == *"$said"* ]]
  done
}

# The AIDE installer, with the seams of the package lists in its
# environment as harden passes them on, and its aide.conf and backups in the
# temp directory.
aide_installer() {
  run sudo env PATH="$STUB:$PATH" \
    LS_APT_UPDATE_STAMP="$STAMP" LS_APT_LISTS_DIR="$LISTS" \
    LS_AIDE_CONF="$STUB/aide.conf" LS_AIDE_DB="$STUB/aide.db" LS_BACKUP_DIR="$STUB/backups" \
    bash "$REPO_ROOT/scripts/install-aide.sh" --no-baseline
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
}

# The calls of apt-get update and apt-get install, in their order, as one
# line.
apt_get_sequence() {
  { grep -E '^apt-get (update|install)( |$)' "$CALLS" || true; } | cut -d' ' -f2 | paste -sd' ' -
}

@test "PIN: the AIDE installer with an update stamp one hour old runs apt-get update all the same" {
  touch -d '1 hour ago' "$STAMP"
  aide_installer
  [ "$status" -eq 0 ]
  cat "$CALLS"
  [ "$(apt_get_sequence)" = "update install" ]
  [ "$(calls '^apt-get install -y aide aide-common$')" -eq 1 ]
}

@test "the AIDE installer with an update stamp seven hours old runs apt-get update first" {
  touch -d '7 hours ago' "$STAMP"
  aide_installer
  [ "$status" -eq 0 ]
  cat "$CALLS"
  [ "$(apt_get_sequence)" = "update install" ]
}

@test "harden with a fresh update stamp whose install fails once" {
  touch -d '1 hour ago' "$STAMP"
  echo 1 > "$STUB/apt.install.failures"
  harden
  [ "$status" -eq 0 ]
  # The lists may lack a package: one update, then the install again.
  [ "$(apt_sequence)" = "install update install" ]
  [[ "$output" == *"apt install failed with package lists that were not updated"* ]]
}

@test "harden with a fresh update stamp whose install fails twice" {
  touch -d '1 hour ago' "$STAMP"
  echo 2 > "$STUB/apt.install.failures"
  harden
  # The second failure ends the run as a failed install always did.
  [ "$status" -ne 0 ]
  [ "$(apt_sequence)" = "install update install" ]
}

@test "harden with an old update stamp whose install fails once" {
  touch -d '7 hours ago' "$STAMP"
  echo 1 > "$STUB/apt.install.failures"
  harden
  [ "$status" -ne 0 ]
  [ "$(apt_sequence)" = "update install" ]
}

# --- Lynis and chkrootkit

@test "harden and the scanners" {
  touch -d '1 hour ago' "$STAMP"
  harden
  [ "$status" -eq 0 ]
  [ -n "$RUN_JSON" ]
  [ "$(calls '^lynis ')" -eq 0 ]
  [ "$(calls '^chkrootkit')" -eq 0 ]
  # No scanner behind timeout either; what else a run bounds is not this
  # test's subject.
  [ "$(calls '^timeout .*(lynis|chkrootkit)')" -eq 0 ]
  # The run says so, in its output and among its findings, and names audit:
  # without it, a harden run would just show fewer findings than before.
  [[ "$output" == *"Lynis and chkrootkit do not run in harden"* ]]
  local note
  note="$(finding scan.not_run_in_harden)"
  [ "$(jq 'length' <<<"$note")" -eq 1 ]
  [ "$(jq -r '.[0].severity' <<<"$note")" = "info" ]
  [ "$(jq -r '.[0].status' <<<"$note")" = "ok" ]
  [[ "$(jq -r '.[0].title' <<<"$note")" == *audit* ]]
  # The fast look at the run's own result stays.
  [ "$(calls '^verify-baseline ')" -eq 1 ]
  [ "$(calls '^verify-processes ')" -eq 1 ]
  [ "$(finding firewall.disabled | jq 'length')" -eq 1 ]
}

@test "an audit and the scanners" {
  provision audit
  [ "$status" -eq 0 ]
  [ -n "$RUN_JSON" ]
  [ "$(calls '^lynis audit system')" -eq 1 ]
  # chkrootkit runs bounded: its chkdirs can block (issue #147).
  [ "$(calls '^timeout 120 chkrootkit$')" -eq 1 ]
  [ "$(calls '^chkrootkit')" -eq 1 ]
  [ "$(finding scan.not_run_in_harden | jq 'length')" -eq 0 ]
  [ "$(calls '^verify-baseline ')" -eq 1 ]
  [ "$(calls '^verify-processes ')" -eq 1 ]
}

@test "a quick audit and the scanners" {
  provision audit --quick
  [ "$status" -eq 0 ]
  [ -n "$RUN_JSON" ]
  [ "$(calls '^lynis audit system')" -eq 1 ]
  [ "$(calls '^chkrootkit')" -eq 0 ]
  # chkrootkit does not run bounded either; what else a run bounds is not
  # this test's subject.
  [ "$(calls '^timeout .*chkrootkit')" -eq 0 ]
  [ "$(finding scan.not_run_in_harden | jq 'length')" -eq 0 ]
}

# --- rkhunter --propupd

@test "harden without a property database of rkhunter" {
  touch -d '1 hour ago' "$STAMP"
  harden
  [ "$status" -eq 0 ]
  [ "$(calls '^rkhunter --propupd')" -eq 1 ]
}

@test "harden with an empty property database of rkhunter" {
  touch -d '1 hour ago' "$STAMP"
  : > "$RK_DAT"
  harden
  [ "$status" -eq 0 ]
  [ "$(calls '^rkhunter --propupd')" -eq 1 ]
}

@test "harden with a property database newer than dpkg's status file" {
  touch -d '1 hour ago' "$STAMP"
  echo "Version:2024010101" > "$RK_DAT"
  touch -d '1 hour ago' "$RK_DAT"
  harden
  [ "$status" -eq 0 ]
  [ "$(calls '^rkhunter --propupd')" -eq 0 ]
  [[ "$output" == *"rkhunter --propupd skipped: no package changed since the last one"* ]]
}

@test "harden with dpkg's status file newer than the property database" {
  touch -d '1 hour ago' "$STAMP"
  echo "Version:2024010101" > "$RK_DAT"
  touch -d '2 days ago' "$RK_DAT"
  harden
  [ "$status" -eq 0 ]
  [ "$(calls '^rkhunter --propupd')" -eq 1 ]
}
