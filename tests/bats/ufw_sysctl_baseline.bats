#!/usr/bin/env bats
# The hardening baseline and the firewall must not contradict each other.
#
# The sysctl baseline (security/config/sysctl-hardening.conf) wants
# net.ipv4.conf.{all,default}.log_martians = 1. The ufw package ships
# /etc/ufw/sysctl.conf with net/ipv4/conf/{all,default}/log_martians=0, and
# /etc/default/ufw points IPT_SYSCTL at it. ufw-framework(8), KERNEL
# PARAMETERS: "/etc/ufw/sysctl.conf overrides values in the system
# systcl.conf". So once UFW is enabled the live value is 0 and the daily
# check reports the baseline as violated. Harden therefore sets the keys the
# baseline names to the baseline's values in UFW's own file, before it
# enables UFW.
#
# The fixture below has the shape of the file of ufw 0.36.2 (Ubuntu): keys
# with slashes, no spaces around "=", commented-out keys, blank lines.
# ufw and sysctl are stubs; the stub of `ufw --force enable` keeps a copy of
# the file as UFW would read it at that moment.
# Runs as root on the disposable CI runner; skipped everywhere else,
# because harden installs below /etc and /usr/local/lib.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  UFW_CONF="$STUB/ufw-sysctl.conf"
  BACKUPS="$STUB/backups"
  # UFW's ufw.conf (LS_UFW_CONF), which harden reads for an active firewall:
  # it does not start at boot, so harden enables an active firewall as well.
  # The runner's /etc/ufw/ufw.conf is not read.
  UFW_MAIN_CONF="$STUB/ufw.conf"
  printf 'ENABLED=no\n' > "$UFW_MAIN_CONF"
  cat > "$UFW_CONF" <<'EOF'
#
# Configuration file for setting network variables. Please note these settings
# override /etc/sysctl.conf and /etc/sysctl.d.
#

# Uncomment this to allow this host to route packets between interfaces
#net/ipv4/ip_forward=1

net/ipv4/conf/all/accept_redirects=0
net/ipv4/conf/default/accept_redirects=0
net/ipv6/conf/all/accept_redirects=0

# Ignore bogus ICMP errors
net/ipv4/icmp_echo_ignore_broadcasts=1
net/ipv4/icmp_echo_ignore_all=0

# Don't log Martian Packets (impossible addresses)
net/ipv4/conf/all/log_martians=0
net/ipv4/conf/default/log_martians=0

# a key the baseline names, left commented out by the administrator
#net/ipv4/conf/all/rp_filter=0
EOF
  local cmd
  for cmd in apt apt-get systemctl rkhunter chkrootkit lynis sysctl curl gpg python3; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  # sshd -T prints a configuration that names no port, so the rule for SSH
  # can be added and UFW is enabled.
  printf '#!/usr/bin/env bash\necho "sshd $*" >> "%s"\nif [ "$1" = -T ]; then echo "permitrootlogin no"; fi\nexit 0\n' "$CALLS" > "$STUB/sshd"
  chmod +x "$STUB/sshd"

  # ufw: "--force enable" makes it active and keeps the file as UFW would
  # read it then (ufw-init applies IPT_SYSCTL when it starts the firewall).
  cat > "$STUB/ufw" <<EOF
#!/usr/bin/env bash
echo "ufw \$*" >> "$CALLS"
case "\$1" in
  --force)
    if [ "\$2" = "enable" ]; then
      touch "$STUB/ufw.active"
      if [ -f "$UFW_CONF" ]; then cp "$UFW_CONF" "$STUB/ufw-conf-at-enable"; fi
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
  # The backup directory is created by root.
  sudo rm -rf "$STUB"
}

# Runs provision-security.sh with UFW's file and the backup directory moved
# into the temp directory, and leaves the path of that run's JSON in
# $RUN_JSON, taken from the run's own output.
provision() {
  run sudo env PATH="$STUB:$PATH" LS_UFW_SYSCTL_CONF="$UFW_CONF" LS_UFW_CONF="$UFW_MAIN_CONF" \
    LS_BACKUP_DIR="$BACKUPS" bash "$REPO_ROOT/scripts/provision-security.sh" "$@"
  [ "$status" -eq 0 ]
  RUN_JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$RUN_JSON" ]
}

# Line number of the first call that matches $1, of the last one for
# line_of_last, nothing when there is none.
line_of() {
  grep -n "$1" "$CALLS" | head -n 1 | cut -d: -f1
}
line_of_last() {
  grep -n "$1" "$CALLS" | tail -n 1 | cut -d: -f1
}

# The backups of UFW's file in this run's backup directory.
ufw_backups() {
  sudo find "$BACKUPS" -maxdepth 1 -name 'ufw-sysctl.conf_*' 2>/dev/null
}

@test "harden sets the keys of the baseline in UFW's file and keeps the old file in the backup" {
  cp "$UFW_CONF" "$UFW_CONF.orig"
  provision harden
  grep -qx 'net/ipv4/conf/all/log_martians=1' "$UFW_CONF"
  grep -qx 'net/ipv4/conf/default/log_martians=1' "$UFW_CONF"
  run grep -E '^net/ipv4/conf/(all|default)/log_martians=0$' "$UFW_CONF"
  [ "$status" -ne 0 ]
  # The old file is in the backup, unchanged.
  [ "$(ufw_backups | wc -l)" -eq 1 ]
  sudo cmp "$(ufw_backups)" "$UFW_CONF.orig"
}

@test "every key of the baseline that UFW's file sets differently is aligned, not only log_martians" {
  # Both spellings of the key name occur in the wild: with slashes (UFW) and
  # the value with or without spaces around "=".
  printf 'net/ipv4/tcp_syncookies=0\nnet/ipv4/conf/all/rp_filter = 0\n' >> "$UFW_CONF"
  provision harden
  grep -qx 'net/ipv4/tcp_syncookies=1' "$UFW_CONF"
  grep -qx 'net/ipv4/conf/all/rp_filter = 1' "$UFW_CONF"
}

@test "the alignment changes no other line of UFW's file" {
  cp "$UFW_CONF" "$UFW_CONF.orig"
  provision harden
  # The file equals the fixture with exactly the two log_martians lines
  # turned to 1: every other line, comments and order included, is the same.
  sed 's#^\(net/ipv4/conf/\(all\|default\)/log_martians\)=0$#\1=1#' "$UFW_CONF.orig" > "$UFW_CONF.expected"
  run cmp -s "$UFW_CONF.expected" "$UFW_CONF.orig"
  [ "$status" -ne 0 ]
  cmp "$UFW_CONF" "$UFW_CONF.expected"
}

@test "a commented-out key and a key the baseline does not name stay as they are" {
  provision harden
  grep -qx '#net/ipv4/conf/all/rp_filter=0' "$UFW_CONF"
  run grep -E '^net/ipv4/conf/all/rp_filter' "$UFW_CONF"
  [ "$status" -ne 0 ]
  grep -qx 'net/ipv4/icmp_echo_ignore_all=0' "$UFW_CONF"
  grep -qx 'net/ipv4/icmp_echo_ignore_broadcasts=1' "$UFW_CONF"
}

@test "a file the baseline already agrees with is not touched and gets no backup" {
  sed -i 's#^\(net/ipv4/conf/\(all\|default\)/log_martians\)=0$#\1=1#' "$UFW_CONF"
  cp -p "$UFW_CONF" "$UFW_CONF.orig"
  provision harden
  cmp "$UFW_CONF" "$UFW_CONF.orig"
  [ "$(stat -c %Y "$UFW_CONF")" = "$(stat -c %Y "$UFW_CONF.orig")" ]
  [ -z "$(ufw_backups)" ]
}

@test "a second harden changes nothing more and makes no second backup" {
  provision harden
  cp -p "$UFW_CONF" "$UFW_CONF.after-first"
  sleep 1
  provision harden
  # Exactly one backup, from the first run; the second run left the file alone.
  [ "$(ufw_backups | wc -l)" -eq 1 ]
  cmp "$UFW_CONF" "$UFW_CONF.after-first"
  [ "$(stat -c %Y "$UFW_CONF")" = "$(stat -c %Y "$UFW_CONF.after-first")" ]
}

@test "a missing UFW file is no error and is not created" {
  rm -f "$UFW_CONF"
  provision harden
  [ ! -e "$UFW_CONF" ]
  run sudo jq -r '[.findings // [] | .[] | select(.id == "firewall.ufw_sysctl_not_aligned")] | length' "$RUN_JSON"
  [ "$output" -eq 0 ]
  [ -z "$(ufw_backups)" ]
}

@test "the alignment comes before ufw --force enable" {
  provision harden
  [ -f "$STUB/ufw-conf-at-enable" ]
  # UFW reads the baseline's value when it starts.
  grep -qx 'net/ipv4/conf/all/log_martians=1' "$STUB/ufw-conf-at-enable"
  grep -qx 'net/ipv4/conf/default/log_martians=1' "$STUB/ufw-conf-at-enable"
}

@test "the baseline is applied again after the UFW step, for a firewall that was already active" {
  # ufw-init start does nothing when the firewall is already started
  # (ufw-init-functions, ufw_start: "Firewall already started"), so the
  # file is not read again; the baseline must be re-applied by harden. The
  # firewall is active but does not start at boot (ENABLED=no in ufw.conf),
  # so harden enables it.
  touch "$STUB/ufw.active"
  grep -qx 'ENABLED=no' "$UFW_MAIN_CONF"
  provision harden
  local enable last
  enable="$(line_of '^ufw --force enable')"
  last="$(line_of_last '^sysctl --system')"
  [ -n "$enable" ]
  [ -n "$last" ]
  [ "$last" -gt "$enable" ]
}

@test "an audit does not touch UFW's file" {
  cp -p "$UFW_CONF" "$UFW_CONF.orig"
  provision audit
  cmp "$UFW_CONF" "$UFW_CONF.orig"
  [ -z "$(ufw_backups)" ]
}

@test "plan mode names the change of UFW's file and changes nothing" {
  cp -p "$UFW_CONF" "$UFW_CONF.orig"
  local plan="$STUB/plan.json"
  run env LS_PLAN_OUT="$plan" LS_UFW_SYSCTL_CONF="$UFW_CONF" \
    bash "$REPO_ROOT/scripts/provision-security.sh" plan
  [ "$status" -eq 0 ]
  run jq -r --arg p "$UFW_CONF" '[.actions[] | select(.target == $p)] | length' "$plan"
  [ "$output" -eq 1 ]
  run jq -r --arg p "$UFW_CONF" '.actions[] | select(.target == $p) | "\(.type) \(.action) \(.detail)"' "$plan"
  [[ "$output" == "config update "* ]]
  [[ "$output" == *"net.ipv4.conf.all.log_martians"* ]]
  [[ "$output" == *"net.ipv4.conf.default.log_martians"* ]]
  cmp "$UFW_CONF" "$UFW_CONF.orig"
}

@test "plan mode names no change when UFW's file already agrees with the baseline" {
  sed -i 's#^\(net/ipv4/conf/\(all\|default\)/log_martians\)=0$#\1=1#' "$UFW_CONF"
  local plan="$STUB/plan.json"
  run env LS_PLAN_OUT="$plan" LS_UFW_SYSCTL_CONF="$UFW_CONF" \
    bash "$REPO_ROOT/scripts/provision-security.sh" plan
  [ "$status" -eq 0 ]
  run jq -r --arg p "$UFW_CONF" '[.actions[] | select(.target == $p)] | length' "$plan"
  [ "$output" -eq 0 ]
}
