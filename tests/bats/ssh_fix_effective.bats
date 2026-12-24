#!/usr/bin/env bats
# The SSH password fix (ssh.password_auth_enabled) and the configuration
# sshd really uses. sshd takes the first value it obtains for a keyword,
# and Debian and Ubuntu include /etc/ssh/sshd_config.d/*.conf at the start
# of sshd_config, so options set there override sshd_config
# (sshd_config(5), OpenSSH 10.2p1, Ubuntu). sshd -T prints the effective
# configuration (sshd(8)).
#
# sshd is a stub: -t exits with the status in $STUB/sshd.t.rc (0 without
# the file), -T prints $STUB/sshd.T, the effective configuration in the
# shape sshd -T writes (lowercase keyword, a space, the value). sudo is a
# stub that logs its call and runs the command. LS_SSHD_CONFIG_D points the
# fix at a drop-in directory of the test, LS_BACKUP_DIR keeps the backup
# in the test's own directory.
# Runs as root on the disposable CI runner: the fix edits
# /etc/ssh/sshd_config, which setup saves and teardown puts back. The fix
# asks the key login check first; key_login_yes.bash gives it a yes.

load key_login_yes

SSHD_FIXTURE='Include /etc/ssh/sshd_config.d/*.conf
PasswordAuthentication yes'

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  DROPINS="$STUB/sshd_config.d"
  mkdir -p "$DROPINS"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\necho "sudo $*" >> "%s"\nexec "$@"\n' "$CALLS" > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  give_the_check_a_yes "$STUB" "$CALLS"
  cat > "$STUB/sshd" <<EOF
#!/usr/bin/env bash
echo "sshd \$*" >> "$CALLS"
if [ "\$1" = "-T" ] && [ "\${2:-}" = "-C" ]; then
  cat "$BATS_TEST_DIRNAME/fixtures/sshd-T-key-login.txt"
  exit 0
fi
for a in "\$@"; do
  case "\$a" in
    -t) exit "\$(cat "$STUB/sshd.t.rc" 2>/dev/null || echo 0)" ;;
    -T) cat "$STUB/sshd.T" 2>/dev/null; exit 0 ;;
  esac
done
exit 0
EOF
  chmod +x "$STUB/sshd"

  sudo mkdir -p /etc/ssh
  ORIG="$STUB/sshd_config.orig"
  if [[ -f /etc/ssh/sshd_config ]]; then
    sudo cp -a /etc/ssh/sshd_config "$ORIG"
  else
    : > "$ORIG"
  fi
  printf '%s\n' "$SSHD_FIXTURE" | sudo tee /etc/ssh/sshd_config >/dev/null
}

teardown() {
  # ORIG is set only after setup saved the real sshd_config; without it
  # nothing was changed and nothing may be restored.
  [ -n "${ORIG:-}" ] || return 0
  sudo cp -a "$ORIG" /etc/ssh/sshd_config
  sudo rm -rf "$STUB"
}

# Run the fix as root and leave the path of this run's JSON in JSON, taken
# from the run's own output (it logs "JSON:   <path>") and not from the
# newest file in the shared log directory, which another test may have
# written.
run_fix() {
  run sudo env PATH="$STUB:$PATH" LS_SSHD_CONFIG_D="$DROPINS" LS_BACKUP_DIR="$STUB/backups" \
    LS_SSHD_CONFIG="$STUB/sshd_config" \
    bash "$REPO_ROOT/scripts/provision-security.sh" fix --fix ssh.password_auth_enabled
  JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
}

# A top-level key of the run's JSON, "absent" when the run did not write it.
key() {
  sudo jq -r --arg k "$1" 'if has($k) then .[$k] else "absent" end' "$JSON"
}

# How many calls of the stubs start with $1.
calls() {
  grep -c "^$1" "$CALLS" || true
}

@test "the SSH fix is applied when sshd -T then reports password login off" {
  printf 'port 22\npermitrootlogin without-password\npasswordauthentication no\n' > "$STUB/sshd.T"
  run_fix
  [ "$status" -eq 0 ]
  [ -n "$JSON" ]
  [ "$(key fix_applied)" = "true" ]
  [ "$(key fix_note)" = "SSH password auth disabled" ]
  [ "$(key fix_error)" = "absent" ]
  run sudo cat /etc/ssh/sshd_config
  [ "$output" = "Include /etc/ssh/sshd_config.d/*.conf
PasswordAuthentication no" ]
  local check_line reload_line
  check_line="$(grep -n "^sshd -t" "$CALLS" | head -n 1 | cut -d: -f1)"
  reload_line="$(grep -n "^systemctl reload ssh.service$" "$CALLS" | head -n 1 | cut -d: -f1)"
  [ -n "$check_line" ]
  [ -n "$reload_line" ]
  [ "$check_line" -lt "$reload_line" ]
  # The script runs as root in fix mode (it ends at its root check
  # otherwise), so the handler calls nothing through sudo.
  [ "$(calls 'sudo ')" = "0" ]
}

@test "the SSH fix is not applied while the effective configuration keeps password login on" {
  local name expected_error
  for name in one-drop-in-sets-yes drop-ins-around-the-baseline-set-yes no-drop-in-sets-it sshd-T-reports-nothing; do
    echo "case: $name"
    rm -f "$DROPINS"/*.conf "$STUB/sshd.T"
    : > "$CALLS"
    printf '%s\n' "$SSHD_FIXTURE" | sudo tee /etc/ssh/sshd_config >/dev/null
    # The error names what sshd -T says and the drop-ins that set
    # PasswordAuthentication to anything but no.
    case "$name" in
      one-drop-in-sets-yes)
        # cloud-init writes this file when it allows password login.
        printf 'PasswordAuthentication yes\n' > "$DROPINS/50-cloud-init.conf"
        printf 'passwordauthentication yes\n' > "$STUB/sshd.T"
        expected_error="sshd -T reports passwordauthentication yes after the change: another file of the sshd configuration still sets it: $DROPINS/50-cloud-init.conf"
        ;;
      drop-ins-around-the-baseline-set-yes)
        # A file that sorts before the baseline's drop-in wins over it;
        # keywords are case-insensitive. The baseline's drop-in says no.
        printf 'passwordauthentication yes\n' > "$DROPINS/00-early.conf"
        cp "$REPO_ROOT/security/config/ssh/00-linux-setup.conf" "$DROPINS/00-linux-setup.conf"
        printf 'PasswordAuthentication yes\n' > "$DROPINS/50-cloud-init.conf"
        printf 'passwordauthentication yes\n' > "$STUB/sshd.T"
        expected_error="sshd -T reports passwordauthentication yes after the change: another file of the sshd configuration still sets it: $DROPINS/00-early.conf, $DROPINS/50-cloud-init.conf"
        ;;
      no-drop-in-sets-it)
        printf 'Banner none\n' > "$DROPINS/10-banner.conf"
        printf 'passwordauthentication yes\n' > "$STUB/sshd.T"
        expected_error="sshd -T reports passwordauthentication yes after the change: no file in $DROPINS sets it, so another file of the sshd configuration or the default (yes) does"
        ;;
      sshd-T-reports-nothing)
        : > "$STUB/sshd.T"
        expected_error="sshd -T did not report passwordauthentication after the change"
        ;;
    esac
    run_fix
    [ "$status" -eq 0 ]
    [ -n "$JSON" ]
    [ "$(key fix_applied)" = "false" ]
    [ "$(key fix_note)" = "absent" ]
    [ "$(key fix_error)" = "$expected_error" ]
    # sshd_config is put back as it was, and sshd is not reloaded.
    run sudo cat /etc/ssh/sshd_config
    [ "$output" = "$SSHD_FIXTURE" ]
    [ "$(calls 'systemctl reload ssh')" = "0" ]
  done
}
