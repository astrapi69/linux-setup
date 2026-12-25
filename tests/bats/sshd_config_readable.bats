#!/usr/bin/env bats
# harden, the fixes and the rollback on a machine where the SSH service has
# not run yet.
#
# sshd -t and sshd -T accept the configuration only when the privilege
# separation directory exists (sshd.c, OpenSSH 9.6p1, lines 1981-1998);
# the SSH service creates it when it starts (RuntimeDirectory=sshd in
# ssh.service of openssh-server). sshd -G prints the configuration before
# that check (lines 1815-1816). The sshd stub does the same with $RUNDIR:
# while it is missing, -t and -T write sshd's message to stderr and exit
# 255; once it is there, -T prints $STUB/sshd.config. -G prints it whether
# the directory is there or not. With $STUB/sshd.unreadable every call
# fails, as with a configuration sshd cannot read. With $STUB/sshd.no-G,
# -G fails as in an sshd older than OpenSSH 9.3, which does not have it.
# Each call is logged with dir=yes or dir=no.
#
# harden, the fixes and the restore of an sshd_config (rollback.sh) create
# the directory before they ask sshd
# (ensure_sshd_runtime_dir, common.sh; the runs pass LS_SSHD_RUNTIME_DIR,
# its test seam), so sshd -t judges the configuration and the port of the
# SSH server comes from it. The one exception is harden's first question
# to the key login check, asked before the run changes anything, as the
# preview asks it. When sshd prints no configuration at all, the port is
# unknown: UFW gets no rule and the firewall is left as it is.
#
# Runs as root on the disposable CI runner; skipped everywhere else,
# because harden installs below /etc and /usr/local/lib and the SSH fix
# edits /etc/ssh/sshd_config, which setup saves and teardown puts back.

load key_login_yes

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
if [ "\$1" = -G ] && [ -f "$STUB/sshd.no-G" ]; then
  echo "sshd: invalid option -- 'G'" >&2
  exit 1
fi
case "\$1" in
  -t | -T)
    if [ "\$dir" = no ]; then
      echo "Missing privilege separation directory: /run/sshd" >&2
      exit 255
    fi
    if [ "\$1" = -T ]; then
      # The key login check asks with -C; with $STUB/key-login it gets a
      # configuration that lets a user in with a key.
      if [ "\${2:-}" = -C ] && [ -f "$STUB/key-login" ]; then
        cat "$BATS_TEST_DIRNAME/fixtures/sshd-T-key-login.txt"
      else
        cat "$STUB/sshd.config"
      fi
    fi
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

# Run provision-security.sh as root, from the tree in TREE (the checkout
# unless a case sets it), and leave the path of that run's JSON in
# RUN_JSON, taken from the run's own output.
provision() {
  run sudo env PATH="$STUB:$PATH" LS_SSHD_RUNTIME_DIR="$RUNDIR" \
    LS_SSHD_CONFIG_D="$STUB/sshd_config.d" LS_BACKUP_DIR="$STUB/backups" \
    LS_SSHD_CONFIG="$STUB/sshd_config" \
    bash "${TREE:-$REPO_ROOT}/scripts/provision-security.sh" "$@"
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

@test "harden creates the missing directory and allows the port the configuration names" {
  provision harden
  [ "$(sudo stat -c '%U %G %a' "$RUNDIR")" = "root root 755" ]
  # The key login check is asked before the run changes anything, as the
  # preview asks it: its sshd -T finds no directory, so the answer is
  # "cannot tell" and harden leaves SSH as it is (no sshd -t, no drop-in,
  # no reload). The directory is created in the SSH step all the same.
  [[ "$(first_call '^sshd ')" == "sshd -T -C user="*" dir=no" ]]
  [[ "$output" == *"SSH key login: cannot tell: sshd -T -C user="*" failed"* ]]
  [ "$(finding ssh.baseline_not_applied | jq 'length')" -eq 1 ]
  [ ! -e /etc/ssh/sshd_config.d/00-linux-setup.conf ]
  run grep -E "^(sshd -t|systemctl reload (ssh|sshd)(\.service)?$)" "$CALLS"
  [ "$status" -ne 0 ]
  # The firewall step reads the ports with the directory there.
  [ "$(first_call '^sshd -T dir=')" = "sshd -T dir=yes" ]
  local allow enable
  allow="$(line_of '^ufw allow 2222/tcp')"
  enable="$(line_of '^ufw --force enable')"
  [ -n "$allow" ]
  [ -n "$enable" ]
  [ "$allow" -lt "$enable" ]
  run grep "^ufw allow OpenSSH" "$CALLS"
  [ "$status" -ne 0 ]
}

@test "harden's firewall step creates the missing directory itself when the SSH baseline is not applied" {
  # A tree without the baseline drop-in: harden skips its SSH block, which
  # would otherwise have created the directory before the firewall step.
  TREE="$STUB/tree"
  mkdir -p "$TREE"
  cp -a "$REPO_ROOT/." "$TREE/"
  rm -f "$TREE/security/config/ssh/00-linux-setup.conf"
  # An sshd without -G: only sshd -T, which needs the directory, can name
  # the ports.
  touch "$STUB/sshd.no-G"
  provision harden
  [ ! -e /etc/ssh/sshd_config.d/00-linux-setup.conf ]
  run grep "^sshd -t" "$CALLS"
  [ "$status" -ne 0 ]
  [ "$(sudo stat -c '%U %G %a' "$RUNDIR")" = "root root 755" ]
  [ "$(first_call '^sshd ')" = "sshd -T dir=yes" ]
  local allow enable
  allow="$(line_of '^ufw allow 2222/tcp')"
  enable="$(line_of '^ufw --force enable')"
  [ -n "$allow" ]
  [ -n "$enable" ]
  [ "$allow" -lt "$enable" ]
  [ "$(finding firewall.ssh_rule_missing | jq 'length')" -eq 0 ]
}

@test "harden leaves a directory that is there as it is" {
  sudo install -d -m 0700 -o root -g root "$RUNDIR"
  provision harden
  [ "$(sudo stat -c '%U %G %a' "$RUNDIR")" = "root root 700" ]
}

@test "the SSH fix creates the missing directory before the key login check and sshd -t" {
  printf '%s\n' "$SSHD_FIXTURE" | sudo tee /etc/ssh/sshd_config >/dev/null
  # The fix asks the key login check first (key_login_yes.bash gives it a
  # yes, with the stand-in systemctl of ssh_unit_stub.bash).
  give_the_check_a_yes "$STUB" "$CALLS"
  touch "$STUB/key-login"
  provision fix --fix ssh.password_auth_enabled
  [ "$(sudo stat -c '%U %G %a' "$RUNDIR")" = "root root 755" ]
  [[ "$(first_call '^sshd ')" == "sshd -T -C user="*" dir=yes" ]]
  [ "$(first_call '^sshd -t')" = "sshd -t dir=yes" ]
  [ "$(key fix_applied)" = "true" ]
  [ "$(key fix_note)" = "SSH password auth disabled" ]
  run sudo grep -x "PasswordAuthentication no" /etc/ssh/sshd_config
  [ "$status" -eq 0 ]
}

# restore_sshd_config: rollback.sh --restore, as root, of a backup of an
# sshd_config below $STUB/root (LS_RESTORE_ROOT), so that the runner's own
# file stays as it is. RESTORED is the restored file.
restore_sshd_config() {
  RESTORED="$STUB/root/etc/ssh/sshd_config"
  mkdir -p "$STUB/root/etc/ssh" "$STUB/backups"
  printf 'current\n' > "$RESTORED"
  printf 'from-backup\n' > "$STUB/backups/sshd_config_2026-01-01_000000"
  run sudo env PATH="$STUB:$PATH" LS_SSHD_RUNTIME_DIR="$RUNDIR" \
    LS_BACKUP_DIR="$STUB/backups" LS_RESTORE_ROOT="$STUB/root" \
    bash "$REPO_ROOT/scripts/rollback.sh" --restore sshd_config_2026-01-01_000000 "$RESTORED"
}

@test "a restore of sshd_config creates the missing directory before sshd -t" {
  restore_sshd_config
  [ "$status" -eq 0 ]
  [ "$(sudo stat -c '%U %G %a' "$RUNDIR")" = "root root 755" ]
  [ "$(first_call '^sshd ')" = "sshd -t dir=yes" ]
  [ "$(cat "$RESTORED")" = "from-backup" ]
  run grep -x "systemctl reload ssh.service" "$CALLS"
  [ "$status" -eq 0 ]
}

@test "a restore of sshd_config leaves a directory that is there as it is" {
  sudo install -d -m 0700 -o root -g root "$RUNDIR"
  restore_sshd_config
  [ "$status" -eq 0 ]
  [ "$(sudo stat -c '%U %G %a' "$RUNDIR")" = "root root 700" ]
  [[ "$output" != *"Created"* ]]
}

@test "the firewall fix creates the missing directory and allows the port the configuration names" {
  provision fix --fix firewall.disabled
  [ "$(sudo stat -c '%U %G %a' "$RUNDIR")" = "root root 755" ]
  [ "$(first_call '^sshd ')" = "sshd -T dir=yes" ]
  local allow enable
  allow="$(line_of '^ufw allow 2222/tcp')"
  enable="$(line_of '^ufw --force enable')"
  [ -n "$allow" ]
  [ -n "$enable" ]
  [ "$allow" -lt "$enable" ]
  run grep "^ufw allow OpenSSH" "$CALLS"
  [ "$status" -ne 0 ]
  [ "$(key fix_applied)" = "true" ]
}

@test "harden: a configuration sshd cannot read leaves the firewall as it is" {
  touch "$STUB/sshd.unreadable"
  provision harden
  [[ "$output" == *"The ports of the SSH server are unknown: sshd printed no configuration ($STUB/sshd_config: line 1: Bad configuration option: Nonsense); no port is assumed"* ]]
  # No rule, no default policy, no enable: UFW was not touched.
  run grep -E "^ufw (allow|default|--force enable)" "$CALLS"
  [ "$status" -ne 0 ]
  [ "$(finding firewall.ssh_rule_missing | jq 'length')" -eq 1 ]
}

@test "the firewall fix: a configuration sshd cannot read leaves the firewall as it is" {
  touch "$STUB/sshd.unreadable"
  provision fix --fix firewall.disabled
  [[ "$output" == *"The ports of the SSH server are unknown"* ]]
  run grep -E "^ufw (allow|default|--force enable)" "$CALLS"
  [ "$status" -ne 0 ]
  [ "$(key fix_applied)" = "false" ]
  [ "$(key fix_error)" = "The UFW rule for SSH could not be added, the firewall was not enabled" ]
}

# ensure_sshd_runtime_dir on its own, as root.
ensure_dir() {
  run sudo env PATH="$1" LS_SSHD_RUNTIME_DIR="$RUNDIR" \
    bash -c 'source "$1" && ensure_sshd_runtime_dir' ensure "$REPO_ROOT/scripts/common.sh"
  [ "$status" -eq 0 ]
}

@test "ensure_sshd_runtime_dir creates the directory: owner root, mode 0755" {
  ensure_dir "$STUB:$PATH"
  [ "$(sudo stat -c '%U %G %a' "$RUNDIR")" = "root root 755" ]
  [[ "$output" == *"Created $RUNDIR (owner root, mode 0755)"* ]]
}

@test "ensure_sshd_runtime_dir leaves a symbolic link at the path as it is" {
  sudo ln -s "$STUB/elsewhere" "$RUNDIR"
  ensure_dir "$STUB:$PATH"
  [ -L "$RUNDIR" ]
  [ ! -e "$STUB/elsewhere" ]
  [[ "$output" != *"Created"* ]]
}

@test "ensure_sshd_runtime_dir does nothing without an SSH server" {
  # sshd is in /usr/sbin: this PATH holds none.
  run env PATH=/usr/bin:/bin bash -c 'command -v sshd'
  [ "$status" -ne 0 ]
  ensure_dir /usr/bin:/bin
  [ ! -e "$RUNDIR" ]
  [[ "$output" != *"Created"* ]]
}
