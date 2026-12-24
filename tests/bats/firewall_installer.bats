#!/usr/bin/env bats
# install-firewall.sh installs UFW and Fail2ban, sets UFW's default
# policies, allows 22/tcp and enables both. The Fail2ban jail of linux-setup
# is the one harden installs, /etc/fail2ban/jail.d/linux-setup.local; the
# installer installs no jail file of its own beside it, and leaves alone a
# /etc/fail2ban/jail.d/jail.local an earlier version of it copied there.
#
# Runs as root on the disposable CI runner with apt-get, ufw and systemctl
# replaced by stand-ins that log their calls (nothing is installed, the
# firewall is not touched); skipped everywhere else, because the installer
# runs as root and may write below /etc/fail2ban.

FAIL2BAN=/etc/fail2ban
JAIL_D=/etc/fail2ban/jail.d
SECOND=/etc/fail2ban/jail.d/jail.local

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt-get ufw systemctl; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"

  # What is there now is put back in teardown.
  HAD_FAIL2BAN=false
  HAD_JAIL_D=false
  if sudo test -d "$FAIL2BAN"; then HAD_FAIL2BAN=true; fi
  if sudo test -d "$JAIL_D"; then HAD_JAIL_D=true; fi
  if sudo test -f "$SECOND"; then
    sudo cp -a "$SECOND" "$STUB/second.saved"
    sudo rm -f "$SECOND"
  fi
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  sudo rm -f "$SECOND"
  if [ -f "$STUB/second.saved" ]; then
    sudo cp -a "$STUB/second.saved" "$SECOND"
  fi
  if [ "$HAD_JAIL_D" = false ]; then
    sudo rmdir "$JAIL_D" 2>/dev/null || true
  fi
  if [ "$HAD_FAIL2BAN" = false ]; then
    sudo rmdir "$FAIL2BAN" 2>/dev/null || true
  fi
  sudo rm -rf "$STUB"
}

# The names in jail.d, one per line; nothing when there is no jail.d.
jail_d_names() {
  if sudo test -d "$JAIL_D"; then
    sudo ls -A "$JAIL_D"
  fi
}

run_installer() {
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/install-firewall.sh"
  printf '%s\n' "$output"
}

@test "the installer configures UFW and Fail2ban and installs no jail file beside harden's" {
  jail_d_names > "$STUB/jail.d.before"
  run_installer
  [ "$status" -eq 0 ]
  run sudo test -e "$SECOND"
  [ "$status" -ne 0 ]
  jail_d_names > "$STUB/jail.d.after"
  cmp "$STUB/jail.d.before" "$STUB/jail.d.after"
  # The firewall part: UFW's default policies, the SSH rule, UFW and
  # Fail2ban enabled.
  grep -q '^apt-get install -y ufw fail2ban$' "$CALLS"
  grep -qx 'ufw default deny incoming' "$CALLS"
  grep -qx 'ufw default allow outgoing' "$CALLS"
  grep -q '^ufw allow 22/tcp' "$CALLS"
  grep -qx 'ufw --force enable' "$CALLS"
  grep -qx 'systemctl enable --now fail2ban' "$CALLS"
}

@test "a jail.d/jail.local an earlier version of the installer left stays as it is" {
  sudo mkdir -p "$JAIL_D"
  printf '[sshd]\nmaxretry = 7\n' | sudo tee "$SECOND" > /dev/null
  sudo cp -a "$SECOND" "$STUB/second.before"
  run_installer
  [ "$status" -eq 0 ]
  sudo cmp "$STUB/second.before" "$SECOND"
}
