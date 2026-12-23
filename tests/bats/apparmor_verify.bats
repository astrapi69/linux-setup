#!/usr/bin/env bats
# Tests for issue #72: AppArmor verification and enforcement.
# TDD: written before the implementation. Harden test runs under sudo on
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
}

teardown() {
  rm -rf "$STUB"
}

@test "verify flags disabled AppArmor (apparmor.disabled, high)" {
  printf '#!/usr/bin/env bash\nexit 1\n' > "$STUB/aa-status"
  chmod +x "$STUB/aa-status"
  OUT="$STUB/report.json"
  run env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
  run jq -r '.findings[] | select(.id == "apparmor.disabled") | .severity' "$OUT"
  [ "$output" = "high" ]
}

@test "verify flags complain-mode profiles (apparmor.complain_profiles)" {
  cat > "$STUB/aa-status" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  --enabled) exit 0 ;;
  --complaining) echo 2 ;;   # aa-status(8): prints the number of non-enforcing policies
esac
exit 0
EOF
  chmod +x "$STUB/aa-status"
  OUT="$STUB/report.json"
  run env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
  run jq -r '[.findings[] | select(.id == "apparmor.complain_profiles")] | length' "$OUT"
  [ "$output" = "1" ]
}

@test "verify emits no AppArmor findings when enabled and enforcing" {
  cat > "$STUB/aa-status" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  --enabled) exit 0 ;;
  --complaining) echo 0 ;;   # aa-status(8): prints a number, 0 when nothing is non-enforcing
esac
exit 0
EOF
  chmod +x "$STUB/aa-status"
  OUT="$STUB/report.json"
  run env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
  run jq -r '[.findings[] | select(.source == "apparmor")] | length' "$OUT"
  [ "$output" = "0" ]
}

@test "harden installs and enables apparmor" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  grep "^apt install" "$CALLS" | grep -q "apparmor"
  grep "^systemctl enable --now" "$CALLS" | grep -q "apparmor"
}
