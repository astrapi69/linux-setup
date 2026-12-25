#!/usr/bin/env bats
# Tests for issue #109: system settings must actually be applied.
# TDD: written before the implementation. Harden tests run under sudo on
# the disposable CI runner with a stubbed PATH.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sshd sysctl curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  SETTINGS="$STUB/settings.json"
  PROC="$STUB/proc"
  mkdir -p "$PROC"
}

teardown() {
  # Only the CI runner is disposable; a skipped test must not delete real files.
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    if [[ -f /etc/apt/apt.conf.d/20auto-upgrades ]]; then
      sudo rm -f /etc/apt/apt.conf.d/20auto-upgrades
    fi
    sudo rm -rf /etc/systemd/system/security-check.timer.d
    sudo rm -f "$STUB/security.env"
  fi
  rm -rf "$STUB"
}

make_proc() {
  local pid="$1" comm="$2" exe="$3" uid="$4" ppid="$5"
  mkdir -p "$PROC/$pid"
  printf '%s\n' "$comm" > "$PROC/$pid/comm"
  printf 'Name:\t%s\nPPid:\t%s\nUid:\t%s\t%s\t%s\t%s\n' \
    "$comm" "$ppid" "$uid" "$uid" "$uid" "$uid" > "$PROC/$pid/status"
  ln -s "$exe" "$PROC/$pid/exe"
}

@test "verify-processes honors process.allowlist from system settings" {
  make_proc 900 special /home/user/special 0 1
  printf '{"process.allowlist": ["/home/user/special"]}' > "$SETTINGS"
  OUT="$STUB/report.json"
  run env LS_SETTINGS_FILE="$SETTINGS" bash "$REPO_ROOT/scripts/verify-processes.sh" \
    --proc-root "$PROC" --json-out "$OUT" --no-package-check --no-listener-check
  [ "$status" -eq 0 ]
  [ "$(jq '.findings | length' "$OUT")" -eq 0 ]
}

# A process "myserver" (pid 901, not root, below /usr) that listens on port
# 9000, as ss reports it; verify-processes.sh runs with this ss and the
# settings in $SETTINGS and writes its report to $OUT.
run_listener_check() {
  make_proc 901 myserver /usr/bin/myserver 1000 1
  mkdir -p "$STUB/bin"
  cat > "$STUB/bin/ss" <<'EOF'
#!/bin/sh
echo 'tcp LISTEN 0 128 0.0.0.0:9000 0.0.0.0:* users:(("myserver",pid=901,fd=3))'
EOF
  chmod +x "$STUB/bin/ss"
  OUT="$STUB/report.json"
  run env PATH="$STUB/bin:$PATH" LS_SETTINGS_FILE="$SETTINGS" \
    bash "$REPO_ROOT/scripts/verify-processes.sh" \
    --proc-root "$PROC" --json-out "$OUT" --no-package-check
}

@test "verify-processes honors listeners.expected from system settings" {
  printf '{"listeners.expected": ["myserver"]}' > "$SETTINGS"
  run_listener_check
  # exit 0: no finding at all (verify-processes.sh: 0 none, 1 findings)
  [ "$status" -eq 0 ]
  [ "$(jq '[.findings[] | select(.id == "proc.unexpected_listener")] | length' "$OUT")" -eq 0 ]
}

@test "verify-processes flags the same listener when the system settings do not expect it" {
  printf '{}' > "$SETTINGS"
  run_listener_check
  [ "$status" -eq 1 ]
  [ "$(jq '[.findings[] | select(.id == "proc.unexpected_listener")] | length' "$OUT")" -eq 1 ]
}

@test "harden applies updates.auto=false" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  printf '{"updates.auto": false}' > "$SETTINGS"
  run sudo env PATH="$STUB:$PATH" LS_SETTINGS_FILE="$SETTINGS" \
    bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  grep -q 'APT::Periodic::Unattended-Upgrade "0"' /etc/apt/apt.conf.d/20auto-upgrades
}

@test "harden applies timer.schedule=weekly-sun-03:00" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  printf '{"timer.schedule": "weekly-sun-03:00"}' > "$SETTINGS"
  run sudo env PATH="$STUB:$PATH" LS_SETTINGS_FILE="$SETTINGS" \
    bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  [ -f /etc/systemd/system/security-check.timer.d/override.conf ]
  grep -q "OnCalendar=Sun \*-\*-\* 03:00:00" /etc/systemd/system/security-check.timer.d/override.conf
}

@test "harden applies mail.recipient to security.env" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  printf '{"mail.recipient": "a@b.c"}' > "$SETTINGS"
  run sudo env PATH="$STUB:$PATH" LS_SETTINGS_FILE="$SETTINGS" LS_SECURITY_ENV="$STUB/security.env" \
    bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  grep -q 'CHKROOTKIT_MAIL_TO="a@b.c"' "$STUB/security.env"
}
