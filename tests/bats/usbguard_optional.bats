#!/usr/bin/env bats
# Tests for issue #77: optional USBGuard device allowlisting.
# TDD: written before the implementation. Installer test runs under sudo
# on the disposable CI runner with a stubbed PATH.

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
}

teardown() {
  # Only the CI runner is disposable; a skipped test must not delete a real file.
  if [ -n "${GITHUB_ACTIONS:-}" ] && [[ -f /etc/usbguard/rules.conf ]]; then
    sudo rm -f /etc/usbguard/rules.conf
  fi
  rm -rf "$STUB"
}

@test "install-usbguard.sh exists and is executable" {
  [ -x "$REPO_ROOT/scripts/install-usbguard.sh" ]
}

@test "harden does NOT install usbguard by default (opt-in)" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  [ -s "$CALLS" ]
  run bash -c 'grep "^apt install" "$1" | grep -q "usbguard"' _ "$CALLS"
  [ "$status" -eq 1 ]
  ! grep "^apt-get install" "$CALLS" | grep -q "usbguard"
}

@test "install-usbguard installs package, generates policy, enables service" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  printf '#!/usr/bin/env bash\necho "usbguard $*" >> "%s"\nif [ "$1" = "generate-policy" ]; then echo "allow id 1234:5678"; fi\nexit 0\n' "$CALLS" > "$STUB/usbguard"
  chmod +x "$STUB/usbguard"
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/install-usbguard.sh"
  [ "$status" -eq 0 ]
  grep "^apt-get install" "$CALLS" | grep -q "usbguard"
  grep -q "usbguard generate-policy" "$CALLS"
  grep -q "^systemctl enable --now usbguard" "$CALLS"
  [ -f /etc/usbguard/rules.conf ]
}

@test "verify flags usbguard installed but not running" {
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/usbguard"
  chmod +x "$STUB/usbguard"
  cat > "$STUB/systemctl" <<EOF
#!/usr/bin/env bash
echo "systemctl \$*" >> "$CALLS"
if [ "\$1" = "is-active" ]; then
  for a in "\$@"; do [ "\$a" = "usbguard" ] && exit 1; done
fi
exit 0
EOF
  chmod +x "$STUB/systemctl"
  OUT="$STUB/report.json"
  run env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
  run jq -r '[.findings[] | select(.id == "usbguard.not_running")] | length' "$OUT"
  [ "$output" = "1" ]
}

@test "verify emits no usbguard findings when active" {
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/usbguard"
  chmod +x "$STUB/usbguard"
  OUT="$STUB/report.json"
  run env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
  run jq -r '[.findings[] | select(.source == "usbguard")] | length' "$OUT"
  [ "$output" = "0" ]
}
