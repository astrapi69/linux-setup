#!/usr/bin/env bats
# Who restarts the D-Bus daemon after harden has installed its code anew.
# A harden that the daemon itself started is a child process of the
# daemon's service. Restarting that service from inside the script ends
# the script together with the service's control group (systemd.kill(5),
# KillMode=control-group is the default), before the rest of the run.
# Runs as root on the disposable CI runner with a stubbed PATH; skipped
# everywhere else, because it installs below /usr/local/lib and /etc.
#
# RL-002 commit 1: the tests pin today's behaviour; the fix turns the
# assertions marked PIN.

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
  sudo rm -rf /usr/local/lib/linux-setup/backend
  sudo rm -rf /usr/local/lib/linux-setup/venv
  rm -rf "$STUB"
}

@test "a harden started from a terminal restarts the daemon, which then loads the new code" {
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  grep -q "^systemctl restart linux-setupd.service" "$CALLS"
}

@test "a harden started by the daemon does not restart the service it runs in" {
  run sudo env PATH="$STUB:$PATH" LS_DAEMON_RUN=1 bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  # PIN: the script restarts the daemon's service also from inside it.
  run grep "^systemctl restart linux-setupd.service" "$CALLS"
  [ "$status" -eq 0 ]
}

@test "a harden started by the daemon still does what follows the daemon deployment" {
  run sudo env PATH="$STUB:$PATH" LS_DAEMON_RUN=1 bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  grep -q "^systemctl enable --now linux-setupd.service" "$CALLS"
  grep -q "^systemctl enable --now security-check.timer" "$CALLS"
  grep -q "^systemctl enable --now auditd fail2ban apparmor" "$CALLS"
}
