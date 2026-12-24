#!/usr/bin/env bats
# The firewall and remote access: UFW must never be enabled, and its
# defaults never changed, without a rule for the port the SSH server
# listens on (lockout, issue #9), and a run must record the state UFW
# really has, not the one it hoped for.
#
# ufw and sshd are stubs that behave like the real tools where it matters:
# `sshd -T` prints the effective configuration, one "port N" line per Port
# option and one "listenaddress ADDR:PORT" line per address it binds
# (sshd(8), sshd_config(5)); `ufw status` prints "Status: active" or
# "Status: inactive" (ufw(8)), and `ufw --force enable` is what makes it
# active.
# Runs as root on the disposable CI runner; skipped everywhere else,
# because harden installs below /etc and /usr/local/lib.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get systemctl rkhunter chkrootkit lynis sysctl curl gpg python3; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"

  # sshd: -T prints the lines of $STUB/sshd.T, nothing when there is none.
  # By default a configuration that names no port; a case that needs ports
  # writes its own. (When sshd prints no configuration at all, the ports
  # are unknown and UFW is left as it is: sshd_config_readable.bats.)
  printf 'permitrootlogin no\n' > "$STUB/sshd.T"
  cat > "$STUB/sshd" <<EOF
#!/usr/bin/env bash
echo "sshd \$*" >> "$CALLS"
for a in "\$@"; do
  if [ "\$a" = "-T" ] && [ -f "$STUB/sshd.T" ]; then
    cat "$STUB/sshd.T"
  fi
done
exit 0
EOF
  chmod +x "$STUB/sshd"

  # ufw: "allow" fails when $STUB/ufw.allow.fails exists; "--force enable"
  # makes it active unless $STUB/ufw.enable.has-no-effect exists.
  cat > "$STUB/ufw" <<EOF
#!/usr/bin/env bash
echo "ufw \$*" >> "$CALLS"
case "\$1" in
  allow)
    if [ -f "$STUB/ufw.allow.fails" ]; then
      echo "ERROR: Could not find a profile matching '\$2'" >&2
      exit 1
    fi
    ;;
  --force)
    if [ "\$2" = "enable" ] && [ ! -f "$STUB/ufw.enable.has-no-effect" ]; then
      touch "$STUB/ufw.active"
    fi
    ;;
  status)
    if [ -f "$STUB/ufw.active" ]; then echo "Status: active"; else echo "Status: inactive"; fi
    ;;
esac
exit 0
EOF
  chmod +x "$STUB/ufw"
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  sudo rm -f /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
  sudo rm -f /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf
  sudo rm -f /etc/systemd/system/linux-setupd.service
  sudo rm -rf /usr/local/lib/linux-setup/backend
  rm -rf "$STUB"
}

# Runs provision-security.sh and leaves the path of that run's JSON in
# $RUN_JSON, taken from the run's own output.
provision() {
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" "$@"
  [ "$status" -eq 0 ]
  RUN_JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$RUN_JSON" ]
}

# Line number of the first call that matches $1, nothing when there is none.
line_of() {
  grep -n "$1" "$CALLS" | head -n 1 | cut -d: -f1
}

# The findings of this run with the id $1, as a JSON array.
finding() {
  sudo jq -c --arg id "$1" '[.findings // [] | .[] | select(.id == $id)]' "$RUN_JSON"
}

@test "harden opens the port the SSH server listens on before it enables the firewall" {
  printf 'port 2222\nlistenaddress [::]:2222\nlistenaddress 0.0.0.0:2222\n' > "$STUB/sshd.T"
  provision harden
  local allow enable
  allow="$(line_of '^ufw allow 2222/tcp')"
  enable="$(line_of '^ufw --force enable')"
  [ -n "$allow" ]
  [ -n "$enable" ]
  [ "$allow" -lt "$enable" ]
  # Nothing listens on port 22: it stays closed.
  run grep "^ufw allow OpenSSH" "$CALLS"
  [ "$status" -ne 0 ]
  run grep "^ufw allow 22/tcp" "$CALLS"
  [ "$status" -ne 0 ]
}

@test "harden takes the port from a listen address that names its own" {
  printf 'port 22\nlistenaddress 192.0.2.10:2200\n' > "$STUB/sshd.T"
  provision harden
  local allow enable
  allow="$(line_of '^ufw allow 2200/tcp')"
  enable="$(line_of '^ufw --force enable')"
  [ -n "$allow" ]
  [ -n "$enable" ]
  [ "$allow" -lt "$enable" ]
  run grep "^ufw allow OpenSSH" "$CALLS"
  [ "$status" -ne 0 ]
}

@test "harden allows the OpenSSH profile when sshd -T names no port" {
  provision harden
  local allow enable
  allow="$(line_of '^ufw allow OpenSSH')"
  enable="$(line_of '^ufw --force enable')"
  [ -n "$allow" ]
  [ -n "$enable" ]
  [ "$allow" -lt "$enable" ]
  [ "$(finding ufw.openssh_allowed | jq -r '.[0].status')" = "ok" ]
}

@test "harden leaves the firewall as it is when the SSH rule cannot be added" {
  touch "$STUB/ufw.allow.fails"
  provision harden
  run grep "^ufw --force enable" "$CALLS"
  [ "$status" -ne 0 ]
  run grep "^ufw default" "$CALLS"
  [ "$status" -ne 0 ]
  local missing
  missing="$(finding firewall.ssh_rule_missing)"
  [ "$(jq 'length' <<<"$missing")" -eq 1 ]
  [ "$(jq -r '.[0].severity' <<<"$missing")" = "high" ]
  [ "$(jq -r '.[0].status' <<<"$missing")" = "unfixed" ]
  [ "$(finding ufw.openssh_allowed | jq 'length')" -eq 0 ]
  [ "$(finding ufw.enabled | jq 'length')" -eq 0 ]
  [ "$(finding firewall.disabled | jq 'length')" -eq 1 ]
}

@test "harden records the firewall as enabled only when UFW is active" {
  touch "$STUB/ufw.enable.has-no-effect"
  provision harden
  [ "$(finding ufw.enabled | jq 'length')" -eq 0 ]
  local disabled
  disabled="$(finding firewall.disabled)"
  [ "$(jq 'length' <<<"$disabled")" -eq 1 ]
  [ "$(jq -r '.[0].severity' <<<"$disabled")" = "high" ]
  [ "$(jq -r '.[0].status' <<<"$disabled")" = "unfixed" ]
  [ "$(jq -r '.[0].source' <<<"$disabled")" = "ufw" ]
}

@test "harden records an active firewall as enabled" {
  provision harden
  [ "$(finding ufw.enabled | jq -r '.[0].status')" = "ok" ]
  [ "$(finding firewall.disabled | jq 'length')" -eq 0 ]
}

@test "an audit records a firewall that is not active" {
  provision audit
  local disabled
  disabled="$(finding firewall.disabled)"
  [ "$(jq 'length' <<<"$disabled")" -eq 1 ]
  [ "$(jq -r '.[0].status' <<<"$disabled")" = "unfixed" ]
  [ "$(finding ufw.enabled | jq 'length')" -eq 0 ]
  # An audit only asks for the state: no other call of ufw.
  [ -n "$(line_of '^ufw status')" ]
  run grep -v "^ufw status" <(grep "^ufw" "$CALLS")
  [ "$status" -ne 0 ]
}

@test "an audit records an active firewall as enabled" {
  touch "$STUB/ufw.active"
  provision audit
  [ "$(finding ufw.enabled | jq -r '.[0].status')" = "ok" ]
  [ "$(finding firewall.disabled | jq 'length')" -eq 0 ]
}

@test "the firewall fix adds the SSH rule before it enables the firewall" {
  provision fix --fix firewall.disabled
  local allow enable
  allow="$(line_of '^ufw allow OpenSSH')"
  enable="$(line_of '^ufw --force enable')"
  [ -n "$allow" ]
  [ -n "$enable" ]
  [ "$allow" -lt "$enable" ]
  [ "$(sudo jq -r '.fix_applied' "$RUN_JSON")" = "true" ]
  [ "$(sudo jq -r '.fix_note' "$RUN_JSON")" = "UFW enabled" ]
}

@test "the firewall fix does not enable the firewall when the SSH rule cannot be added" {
  touch "$STUB/ufw.allow.fails"
  provision fix --fix firewall.disabled
  run grep "^ufw --force enable" "$CALLS"
  [ "$status" -ne 0 ]
  [ "$(sudo jq -r '.fix_applied' "$RUN_JSON")" = "false" ]
  [[ "$(sudo jq -r '.fix_error' "$RUN_JSON")" == *"rule for SSH"* ]]
}

@test "the firewall fix counts as applied only when UFW is active afterwards" {
  touch "$STUB/ufw.enable.has-no-effect"
  provision fix --fix firewall.disabled
  grep -q "^ufw --force enable" "$CALLS"
  [ "$(sudo jq -r '.fix_applied' "$RUN_JSON")" = "false" ]
  [[ "$(sudo jq -r '.fix_error' "$RUN_JSON")" == *"not active"* ]]
}
