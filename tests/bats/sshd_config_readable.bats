#!/usr/bin/env bats
# harden and the fixes on a machine where the SSH service has not run yet.
#
# sshd -t and sshd -T accept the configuration only when the privilege
# separation directory exists (sshd.c, OpenSSH 9.6p1, lines 1981-1998);
# the SSH service creates it when it starts (RuntimeDirectory=sshd in
# ssh.service of openssh-server). sshd -G prints the configuration before
# that check (lines 1815-1816). The sshd stub does the same with $RUNDIR:
# while it is missing, -t and -T write sshd's message to stderr and exit
# 255; once it is there, -T prints $STUB/sshd.config. -G prints it whether
# the directory is there or not. With $STUB/sshd.unreadable every call
# fails, as with a configuration sshd cannot read. Each call is logged with
# dir=yes or dir=no.
#
# These cases pin what harden and the fixes do today: nothing creates the
# directory (the runs pass LS_SSHD_RUNTIME_DIR, which the scripts do not
# read), so sshd -t fails and the port of the SSH server is taken to be 22.
#
# Runs as root on the disposable CI runner; skipped everywhere else,
# because harden installs below /etc and /usr/local/lib and the SSH fix
# edits /etc/ssh/sshd_config, which setup saves and teardown puts back.

SSHD_FIXTURE='Include /etc/ssh/sshd_config.d/*.conf
PasswordAuthentication yes'

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  RUNDIR="$STUB/run/sshd"
  : > "$CALLS"
  mkdir -p "$STUB/sshd_config.d" "$STUB/run"
  local cmd
  for cmd in apt apt-get systemctl rkhunter chkrootkit lynis sysctl curl gpg python3; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"

  # The effective configuration: the server listens on 2222 only, and
  # password login is off (what the SSH fix checks after its change).
  printf 'port 2222\nlistenaddress 0.0.0.0:2222\npermitrootlogin no\npasswordauthentication no\n' \
    > "$STUB/sshd.config"
  cat > "$STUB/sshd" <<EOF
#!/usr/bin/env bash
dir=no
if [ -d "$RUNDIR" ]; then dir=yes; fi
echo "sshd \$* dir=\$dir" >> "$CALLS"
if [ -f "$STUB/sshd.unreadable" ]; then
  echo "$STUB/sshd_config: line 1: Bad configuration option: Nonsense" >&2
  exit 255
fi
case "\$1" in
  -t | -T)
    if [ "\$dir" = no ]; then
      echo "Missing privilege separation directory: /run/sshd" >&2
      exit 255
    fi
    if [ "\$1" = -T ]; then cat "$STUB/sshd.config"; fi
    ;;
  -G) cat "$STUB/sshd.config" ;;
esac
exit 0
EOF
  chmod +x "$STUB/sshd"

  # ufw: "--force enable" makes it active; "status" says whether it is.
  cat > "$STUB/ufw" <<EOF
#!/usr/bin/env bash
echo "ufw \$*" >> "$CALLS"
case "\$1" in
  --force)
    if [ "\$2" = "enable" ]; then touch "$STUB/ufw.active"; fi
    ;;
  status)
    if [ -f "$STUB/ufw.active" ]; then echo "Status: active"; else echo "Status: inactive"; fi
    ;;
esac
exit 0
EOF
  chmod +x "$STUB/ufw"

  ORIG="$STUB/sshd_config.orig"
  if [[ -f /etc/ssh/sshd_config ]]; then
    sudo cp -a /etc/ssh/sshd_config "$ORIG"
  else
    : > "$ORIG"
  fi
}

teardown() {
  # ORIG is set only after setup saved the real sshd_config; without it
  # nothing was changed and nothing may be restored.
  [ -n "${ORIG:-}" ] || return 0
  sudo cp -a "$ORIG" /etc/ssh/sshd_config
  sudo rm -f /etc/ssh/sshd_config.d/00-linux-setup.conf
  sudo rm -f /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
  sudo rm -f /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf
  sudo rm -f /etc/systemd/system/linux-setupd.service
  sudo rm -rf /usr/local/lib/linux-setup/backend
  sudo rm -rf "$STUB"
}

# Run provision-security.sh as root and leave the path of that run's JSON
# in RUN_JSON, taken from the run's own output.
provision() {
  run sudo env PATH="$STUB:$PATH" LS_SSHD_RUNTIME_DIR="$RUNDIR" \
    LS_SSHD_CONFIG_D="$STUB/sshd_config.d" LS_BACKUP_DIR="$STUB/backups" \
    bash "$REPO_ROOT/scripts/provision-security.sh" "$@"
  [ "$status" -eq 0 ]
  RUN_JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$RUN_JSON" ]
}

# Line number of the first call that matches $1, nothing when there is none.
line_of() {
  grep -n -- "$1" "$CALLS" | head -n 1 | cut -d: -f1
}

# The first logged call that matches $1.
first_call() {
  grep -m 1 -- "$1" "$CALLS"
}

# The findings of this run with the id $1, as a JSON array.
finding() {
  sudo jq -c --arg id "$1" '[.findings // [] | .[] | select(.id == $id)]' "$RUN_JSON"
}

# A top-level key of the run's JSON, "absent" when the run did not write it.
key() {
  sudo jq -r --arg k "$1" 'if has($k) then .[$k] else "absent" end' "$RUN_JSON"
}

@test "harden: the directory stays missing, sshd -t fails and UFW allows the guessed port 22" {
  provision harden
  [ ! -e "$RUNDIR" ]
  [ "$(first_call '^sshd -t')" = "sshd -t dir=no" ]
  # The drop-in was taken out again and sshd was not reloaded.
  [ ! -e /etc/ssh/sshd_config.d/00-linux-setup.conf ]
  run grep "^systemctl reload sshd" "$CALLS"
  [ "$status" -ne 0 ]
  local allow enable
  allow="$(line_of '^ufw allow OpenSSH')"
  enable="$(line_of '^ufw --force enable')"
  [ -n "$allow" ]
  [ -n "$enable" ]
  [ "$allow" -lt "$enable" ]
  run grep "^ufw allow 2222/tcp" "$CALLS"
  [ "$status" -ne 0 ]
}

@test "harden leaves a directory that is there as it is" {
  sudo install -d -m 0700 -o root -g root "$RUNDIR"
  provision harden
  [ "$(sudo stat -c '%U %G %a' "$RUNDIR")" = "root root 700" ]
}

@test "the SSH fix: the directory stays missing and sshd -t fails" {
  printf '%s\n' "$SSHD_FIXTURE" | sudo tee /etc/ssh/sshd_config >/dev/null
  provision fix --fix ssh.password_auth_enabled
  [ ! -e "$RUNDIR" ]
  [ "$(first_call '^sshd -t')" = "sshd -t dir=no" ]
  [ "$(key fix_applied)" = "false" ]
  [ "$(key fix_error)" = "sshd validation failed" ]
  run sudo cat /etc/ssh/sshd_config
  [ "$output" = "$SSHD_FIXTURE" ]
}

@test "the firewall fix: the directory stays missing and UFW allows the guessed port 22" {
  provision fix --fix firewall.disabled
  [ ! -e "$RUNDIR" ]
  local allow enable
  allow="$(line_of '^ufw allow OpenSSH')"
  enable="$(line_of '^ufw --force enable')"
  [ -n "$allow" ]
  [ -n "$enable" ]
  [ "$allow" -lt "$enable" ]
  run grep "^ufw allow 2222/tcp" "$CALLS"
  [ "$status" -ne 0 ]
  [ "$(key fix_applied)" = "true" ]
}

@test "harden: a configuration sshd cannot read gives port 22 and UFW is enabled" {
  touch "$STUB/sshd.unreadable"
  provision harden
  local allow enable
  allow="$(line_of '^ufw allow OpenSSH')"
  enable="$(line_of '^ufw --force enable')"
  [ -n "$allow" ]
  [ -n "$enable" ]
  [ "$allow" -lt "$enable" ]
  [ "$(finding firewall.ssh_rule_missing | jq 'length')" -eq 0 ]
}

@test "the firewall fix: a configuration sshd cannot read gives port 22 and UFW is enabled" {
  touch "$STUB/sshd.unreadable"
  provision fix --fix firewall.disabled
  local allow enable
  allow="$(line_of '^ufw allow OpenSSH')"
  enable="$(line_of '^ufw --force enable')"
  [ -n "$allow" ]
  [ -n "$enable" ]
  [ "$allow" -lt "$enable" ]
  [ "$(key fix_applied)" = "true" ]
}
