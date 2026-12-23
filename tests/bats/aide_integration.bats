#!/usr/bin/env bats
# Tests for issue #75: AIDE file integrity monitoring integration.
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

@test "tuned aide.conf ships with noisy-path excludes" {
  local conf="$REPO_ROOT/security/config/aide.conf"
  [ -f "$conf" ]
  grep -q "^!/var/log" "$conf"
  grep -q "^!/tmp" "$conf"
  grep -q "^!/var/tmp" "$conf"
}

@test "harden installs aide" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  grep "^apt-get install" "$CALLS" | grep -q "aide"
}

@test "verify flags a missing AIDE database (aide.not_initialized)" {
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/aide"
  chmod +x "$STUB/aide"
  OUT="$STUB/report.json"
  run env PATH="$STUB:$PATH" LS_AIDE_DB="$STUB/nonexistent.db" LS_AIDE_REPORT="$STUB/none.json" \
    bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
  run jq -r '[.findings[] | select(.id == "aide.not_initialized")] | length' "$OUT"
  [ "$output" = "1" ]
}

@test "verify merges findings from the last AIDE check report" {
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/aide"
  chmod +x "$STUB/aide"
  touch "$STUB/aide.db"
  cat > "$STUB/aide-report.json" <<'EOF'
{"source":"aide","findings":[{"id":"aide.changes_detected","title":"AIDE found changes","severity":"high","status":"unfixed","source":"aide","detail":"added: 1, changed: 2"}]}
EOF
  OUT="$STUB/report.json"
  run env PATH="$STUB:$PATH" LS_AIDE_DB="$STUB/aide.db" LS_AIDE_REPORT="$STUB/aide-report.json" \
    bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
  run jq -r '[.findings[] | select(.source == "aide")] | length' "$OUT"
  [ "$output" = "1" ]
}

@test "check-aide.sh emits a high finding when aide reports differences" {
  cat > "$STUB/aide" <<'EOF'
#!/usr/bin/env bash
cat <<'OUT'
AIDE found differences between database and filesystem!!
Start timestamp: 2026-01-01 00:00:00
Summary:
  Total number of entries: 123
  Added entries: 1
  Removed entries: 0
  Changed entries: 2
OUT
exit 1
EOF
  chmod +x "$STUB/aide"
  OUT="$STUB/aide-report.json"
  run env PATH="$STUB:$PATH" AIDE_BIN="$STUB/aide" \
    bash "$REPO_ROOT/scripts/check-aide.sh" --json-out "$OUT"
  [ "$status" -eq 1 ]
  run jq -r '.findings[0].id' "$OUT"
  [ "$output" = "aide.changes_detected" ]
  run jq -r '.findings[0].severity' "$OUT"
  [ "$output" = "high" ]
}

@test "check-aide.sh emits no findings when aide reports no differences" {
  cat > "$STUB/aide" <<'EOF'
#!/usr/bin/env bash
echo "AIDE found NO differences between database and filesystem!!"
exit 0
EOF
  chmod +x "$STUB/aide"
  OUT="$STUB/aide-report.json"
  run env PATH="$STUB:$PATH" AIDE_BIN="$STUB/aide" \
    bash "$REPO_ROOT/scripts/check-aide.sh" --json-out "$OUT"
  [ "$status" -eq 0 ]
  run jq -r '.findings | length' "$OUT"
  [ "$output" = "0" ]
}
