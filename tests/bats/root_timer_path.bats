#!/usr/bin/env bats
# Tests for issue #63: the daily root timer must not execute scripts from
# a user-writable repo checkout. Harden must install the executed scripts
# to a root-owned location and point the unit there.
# TDD: written before the fix. Runs under sudo on the disposable CI runner
# with a stubbed PATH; no real package manager or firewall is touched.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sed sshd curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  sudo rm -rf /usr/local/lib/linux-setup
  rm -rf "$STUB"
}

run_harden() {
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
}

UNIT=/etc/systemd/system/security-check.service
LS_LIB=/usr/local/lib/linux-setup/scripts

@test "harden installs verify scripts to a root-owned location" {
  run_harden
  [ "$status" -eq 0 ]
  [ -f "$LS_LIB/verify-security.sh" ]
  [ -f "$LS_LIB/common.sh" ]
  [ "$(stat -c '%U' "$LS_LIB/verify-security.sh")" = "root" ]
  # not writable by group or others
  run stat -c '%a' "$LS_LIB/verify-security.sh"
  [[ "$output" =~ ^7[0-5][0-5]$ ]]
}

@test "security-check.service ExecStart points at the installed copy, not the repo" {
  run_harden
  [ "$status" -eq 0 ]
  run grep "^ExecStart=" "$UNIT"
  [[ "$output" == *"$LS_LIB/verify-security.sh"* ]]
  [[ "$output" != *'${LS_REPO}'* ]]
}

@test "security-check.service WorkingDirectory is not the user-writable repo" {
  run_harden
  [ "$status" -eq 0 ]
  run grep "^WorkingDirectory=" "$UNIT"
  [[ "$output" != *'${LS_REPO}'* ]]
  [[ "$output" == *"/usr/local/lib/linux-setup"* ]]
}

@test "installed verify script is self-contained (common.sh next to it)" {
  run_harden
  [ "$status" -eq 0 ]
  run sudo env LS_SECURITY_REPORT="$STUB/report.json" bash "$LS_LIB/verify-security.sh"
  # findings do not fail the audit (issue #133); a missing library does, and
  # a run that worked leaves a report with the packages section
  [ "$status" -eq 0 ]
  [[ "$output" == *"Findings summary"* ]]
  run jq -e '.packages | has("installed")' "$STUB/report.json"
  [ "$status" -eq 0 ]
}
