#!/usr/bin/env bats
# Coverage tests for Issue #10 remaining findings (RL-002 pin tests).
# These pin the FIXED behaviour. Each test asserts the contract from
# issue #10; stubbed PATH, no real system changes.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sed sshd install mktemp; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
}

teardown() {
  rm -rf "$STUB"
}

# --- B9: detect_os.sh checks ubuntu before debian ---------------------
@test "detect_os.sh checks ubuntu before debian in the grep chain" {
  run grep -n "ubuntu" "$REPO_ROOT/scripts/detect_os.sh"
  local ubuntu_line="${lines[0]}"
  run grep -n "debian" "$REPO_ROOT/scripts/detect_os.sh"
  local debian_line="${lines[0]}"
  local ubuntu_n="${ubuntu_line%%:*}"
  local debian_n="${debian_line%%:*}"
  [ "$ubuntu_n" -lt "$debian_n" ]
}

# --- B7: ensure_yay.sh defines log() ----------------------------------
@test "ensure_yay.sh defines the log function" {
  run grep -n "^log()" "$REPO_ROOT/scripts/ensure_yay.sh"
  [ "$status" -eq 0 ]
}

# --- C4: logrotate watches /var/log/linux-setup/ ----------------------
@test "logrotate config watches /var/log/linux-setup/ log files" {
  run grep -q "/var/log/linux-setup/" "$REPO_ROOT/etc/logrotate.d/linux-setup"
  [ "$status" -eq 0 ]
}

# --- C6: install-security-timer.sh installs the executed scripts ------
# Contract updated by issue #69 (timer consolidation): the canonical unit
# executes /usr/local/lib/linux-setup/scripts/verify-security.sh (#63),
# not the legacy /usr/local/bin/security_check.sh.
@test "install-security-timer.sh installs verify scripts to the root-owned path" {
  run grep -q "/usr/local/lib/linux-setup/scripts/verify-security.sh" "$REPO_ROOT/scripts/install-security-timer.sh"
  [ "$status" -eq 0 ]
}

# --- C6: install-security-timer.sh installs security.env --------------
@test "install-security-timer.sh installs security.env to /etc/linux-setup" {
  run grep -q "/etc/linux-setup/security.env" "$REPO_ROOT/scripts/install-security-timer.sh"
  [ "$status" -eq 0 ]
}

# --- C2: install-auditd.sh uses augenrules --load ---------------------
@test "install-auditd.sh uses augenrules --load instead of systemctl restart auditd" {
  run grep -q "augenrules --load" "$REPO_ROOT/scripts/install-auditd.sh"
  [ "$status" -eq 0 ]
  ! grep -q "systemctl restart auditd" "$REPO_ROOT/scripts/install-auditd.sh"
}

# --- A4: ensure_yay.sh uses mktemp, not /tmp/yay ----------------------
@test "ensure_yay.sh uses mktemp -d instead of /tmp/yay" {
  grep -q "mktemp -d" "$REPO_ROOT/scripts/ensure_yay.sh"
  ! grep -q "/tmp/yay" "$REPO_ROOT/scripts/ensure_yay.sh"
}

# --- A4: install-epubcheck.sh uses mktemp -d instead of /tmp ----------
@test "install-epubcheck.sh uses mktemp -d instead of cd /tmp" {
  grep -q "mktemp -d" "$REPO_ROOT/scripts/install-epubcheck.sh"
  ! grep -q "cd /tmp" "$REPO_ROOT/scripts/install-epubcheck.sh"
}
