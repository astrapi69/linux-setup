#!/usr/bin/env bats
# Tests for issue #120: complete daemon deployment + restart.
# TDD: written before the implementation. Runs under sudo on the
# disposable CI runner with a stubbed PATH (python3 stubbed, offline).

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sshd sysctl curl gpg python3; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  sudo rm -f /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
  sudo rm -f /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf
  sudo rm -f /etc/systemd/system/linux-setupd.service
  rm -rf "$STUB"
}

run_harden() {
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
}

LS_BASE=/usr/local/lib/linux-setup

@test "harden installs all backend-invoked scripts root-owned" {
  run_harden
  [ "$status" -eq 0 ]
  for s in provision-security.sh verify-processes.sh compliance-scan.sh rollback.sh check-aide.sh install-falco.sh install-aide.sh; do
    [ -f "$LS_BASE/scripts/$s" ]
    [ "$(stat -c '%U' "$LS_BASE/scripts/$s")" = "root" ]
  done
}

@test "harden installs security config and profiles for plan/harden" {
  run_harden
  [ "$status" -eq 0 ]
  [ -f "$LS_BASE/security/config/sysctl-hardening.conf" ]
  [ -f "$LS_BASE/security/profiles/desktop.conf" ]
  [ -f "$LS_BASE/security/systemd/security-check.service" ]
}

@test "harden restarts the daemon so new methods are live" {
  run_harden
  [ "$status" -eq 0 ]
  grep -q "^systemctl restart linux-setupd" "$CALLS"
}
