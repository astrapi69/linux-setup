#!/usr/bin/env bats
# Tests for issues #111 (verify parity: the daily timer script must run
# the full check set) and #112 (root-run reports must be readable by
# user-side tools). TDD: written before the implementation.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in systemctl; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
}

teardown() {
  rm -rf "$STUB"
}

@test "verify-security.sh delegates to verify-security-json.sh (single check source)" {
  grep -q "verify-security-json.sh" "$REPO_ROOT/scripts/verify-security.sh"
}

@test "verify-security.sh runs the full check set and prints a findings summary" {
  # stubs that force deviations in every new check
  printf '#!/usr/bin/env bash\nif [ "$1" = "-n" ]; then echo 0; fi\nexit 0\n' > "$STUB/sysctl"
  printf '#!/usr/bin/env bash\nif [ "$1" = "-T" ]; then printf "permitrootlogin yes\\npasswordauthentication yes\\n"; fi\nexit 0\n' > "$STUB/sshd"
  printf '#!/usr/bin/env bash\necho "%s \\"0\\";" "$1"\n' > "$STUB/apt-config"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$STUB/aa-status"
  chmod +x "$STUB/sysctl" "$STUB/sshd" "$STUB/apt-config" "$STUB/aa-status"
  run env PATH="$STUB:$PATH" LS_SYSCTL_CONF="$REPO_ROOT/security/config/sysctl-hardening.conf" \
    LS_SECURITY_REPORT="$STUB/report.json" \
    bash "$REPO_ROOT/scripts/verify-security.sh"
  # An audit that FINDS problems is still a successful audit (issue #133):
  # the systemd service must not be marked failed because of findings.
  [ "$status" -eq 0 ]
  [[ "$output" == *"Checking sysctl baseline"* ]]
  [[ "$output" == *"Checking SSH baseline"* ]]
  [[ "$output" == *"Checking AppArmor"* ]]
  [[ "$output" == *"Findings summary"* ]]
  [[ "$output" == *"[HIGH]"* ]]
}

@test "check-aide.sh as root writes the system-wide report" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  cat > "$STUB/aide" <<'EOF'
#!/usr/bin/env bash
echo "AIDE found differences between database and filesystem!!"
echo "  Added entries: 1"
exit 1
EOF
  chmod +x "$STUB/aide"
  run sudo env PATH="$STUB:$PATH" AIDE_BIN="$STUB/aide" \
    LS_AIDE_SYSTEM_REPORT="$STUB/sys-aide.json" \
    bash "$REPO_ROOT/scripts/check-aide.sh"
  [ "$status" -eq 1 ]
  [ -f "$STUB/sys-aide.json" ]
  jq -e '.findings[0].id == "aide.changes_detected"' "$STUB/sys-aide.json"
}

@test "verify-security-json prefers the system-wide AIDE report" {
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/aide"
  chmod +x "$STUB/aide"
  touch "$STUB/aide.db"
  cat > "$STUB/sys-aide.json" <<'EOF'
{"source":"aide","findings":[{"id":"aide.changes_detected","title":"AIDE found filesystem changes","severity":"high","status":"unfixed","source":"aide"}]}
EOF
  OUT="$STUB/report.json"
  run env PATH="$STUB:$PATH" LS_AIDE_DB="$STUB/aide.db" \
    LS_AIDE_SYSTEM_REPORT="$STUB/sys-aide.json" LS_AIDE_REPORT="$STUB/nonexistent.json" \
    bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
  # LS_AIDE_REPORT points to a missing file: the system report must be used
  run jq -r '[.findings[] | select(.source == "aide")] | length' "$OUT"
  [ "$output" = "1" ]
}

@test "installers ship verify-security-json.sh next to verify-security.sh" {
  grep -q "verify-security-json.sh" "$REPO_ROOT/scripts/provision-security.sh"
  grep -q "verify-security-json.sh" "$REPO_ROOT/scripts/install-security.sh"
  grep -q "verify-security-json.sh" "$REPO_ROOT/scripts/install-security-timer.sh"
}
