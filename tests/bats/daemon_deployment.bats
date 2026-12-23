#!/usr/bin/env bats
# Tests for issue #108: harden must deploy the D-Bus daemon stack.
# polkit policy + D-Bus conf + root-owned backend + venv + systemd unit.
# TDD: written before the implementation. Runs under sudo on the
# disposable CI runner; python3 is stubbed so no network/venv is needed.

setup() {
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
  # Other harden tests may have created a real venv already; remove it so
  # the creation path is exercised deterministically.
  # Only the CI runner is disposable: the harden tests are skipped elsewhere
  # (run_harden), so setup and teardown leave the real system alone there.
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    sudo rm -rf /usr/local/lib/linux-setup/venv
  fi
}

teardown() {
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    sudo rm -f /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
    sudo rm -f /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf
    sudo rm -f /etc/systemd/system/linux-setupd.service
    sudo rm -rf /usr/local/lib/linux-setup/backend
    sudo rm -rf /usr/local/lib/linux-setup/venv
  fi
  rm -rf "$STUB"
}

run_harden() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
}

@test "canonical linux-setupd unit exists and uses the root-owned install" {
  local unit="$REPO_ROOT/security/systemd/linux-setupd.service"
  [ -f "$unit" ]
  run grep "^ExecStart=" "$unit"
  [[ "$output" == *"/usr/local/lib/linux-setup/venv/bin/python"* ]]
  [[ "$output" == *"/usr/local/lib/linux-setup/backend/linux_setupd.py"* ]]
  [[ "$output" != *"$REPO_ROOT"* ]]
}

@test "harden installs the polkit policy" {
  run_harden
  [ "$status" -eq 0 ]
  [ -f /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy ]
  cmp "$REPO_ROOT/packaging/polkit/org.astrapi.linux-setup.policy" \
      /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
}

@test "harden installs the D-Bus conf" {
  run_harden
  [ "$status" -eq 0 ]
  [ -f /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf ]
}

@test "harden installs the backend root-owned" {
  run_harden
  [ "$status" -eq 0 ]
  [ -f /usr/local/lib/linux-setup/backend/linux_setupd.py ]
  [ -f /usr/local/lib/linux-setup/backend/auth.py ]
  [ "$(stat -c '%U' /usr/local/lib/linux-setup/backend/linux_setupd.py)" = "root" ]
}

@test "harden creates the daemon venv and enables the service" {
  run_harden
  [ "$status" -eq 0 ]
  grep -q "^python3 -m venv /usr/local/lib/linux-setup/venv" "$CALLS"
  [ -f /etc/systemd/system/linux-setupd.service ]
  grep -q "^systemctl enable --now linux-setupd" "$CALLS"
}

@test "polkit policy has a single source of truth" {
  [ ! -d "$REPO_ROOT/backend/polkit" ]
  [ -f "$REPO_ROOT/packaging/polkit/org.astrapi.linux-setup.policy" ]
}

@test "venv pip install is skipped when dbus_next is already present" {
  grep -q 'import dbus_next' "$REPO_ROOT/scripts/provision-security.sh"
}
