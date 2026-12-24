#!/usr/bin/env bats
# Integration tests for issue #58: process findings must flow into the
# provision JSON, latest.md and (via the backend) the GUI dashboard.
# TDD: written before the provision-security.sh integration.
# Like provision_mode.bats these run under sudo on the disposable CI runner
# with a stubbed PATH; no real package manager or firewall is touched.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sed sshd curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"

  # Stub verify-processes.sh: emits one fixed finding, exits 1 (findings present).
  # The path of the call log is written into the stand-in here: the script
  # runs through sudo, which does not pass an exported variable on.
  PROC_STUB="$STUB/verify-processes-stub.sh"
  cat > "$PROC_STUB" <<EOF
#!/usr/bin/env bash
echo "verify-processes \$*" >> "$CALLS"
out=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in --json-out) out="\$2"; shift 2 ;; *) shift ;; esac
done
cat > "\$out" <<'JSON'
{"source":"processes","checked":1,"findings":[{"id":"proc.tmp_exec","title":"Executable in world-writable directory","severity":"high","status":"unfixed","source":"processes","pid":"666","comm":"evil","exe":"/tmp/evil","detail":"fixture"}]}
JSON
exit 1
EOF
  chmod +x "$PROC_STUB"
}

teardown() {
  rm -rf "$STUB"
}

run_provision() {
  run sudo env PATH="$STUB:$PATH" LS_VERIFY_PROCESSES="$PROC_STUB" \
    bash "$REPO_ROOT/scripts/provision-security.sh" "$@"
}

# The JSON of the run that just finished, taken from that run's own output
# (it logs "JSON:   <path>") and not from the newest file in the shared log
# directory, which another test may have written.
run_json() {
  local j
  j="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$j" ]
  printf '%s\n' "$j"
}

report_md() {
  local home="$HOME"
  if [[ -n "${SUDO_USER:-}" && "$HOME" == "/root" ]]; then
    home="$(getent passwd "$SUDO_USER" | cut -d: -f6)"
  fi
  printf '%s/linux-setup-report/latest.md' "$home"
}

@test "audit mode merges process findings into the provision JSON" {
  run_provision audit
  [ "$status" -eq 0 ]
  local j
  j="$(run_json)"
  run sudo jq -r '[.findings[] | select(.source == "processes")] | length' "$j"
  [ "$status" -eq 0 ]
  [ "$output" -ge 1 ]
}

@test "audit mode report latest.md lists the process finding" {
  run_provision audit
  [ "$status" -eq 0 ]
  grep -q "proc.tmp_exec" "$(report_md)"
}

@test "process check exit 1 (findings) does not abort the audit" {
  run_provision audit
  [ "$status" -eq 0 ]
}

@test "broken process check output does not abort the audit" {
  printf '#!/usr/bin/env bash\nexit 2\n' > "$PROC_STUB"
  run_provision audit
  [ "$status" -eq 0 ]
}

@test "missing verify-processes script is skipped gracefully" {
  export LS_VERIFY_PROCESSES="$STUB/does-not-exist.sh"
  run sudo env PATH="$STUB:$PATH" LS_VERIFY_PROCESSES="$LS_VERIFY_PROCESSES" \
    bash "$REPO_ROOT/scripts/provision-security.sh" audit
  [ "$status" -eq 0 ]
}

@test "audit mode runs the process check" {
  run_provision audit
  [ "$status" -eq 0 ]
  run grep -c "^verify-processes " "$CALLS"
  [ "$status" -eq 0 ]
  [ "$output" -eq 1 ]
}

@test "fix mode does not run the process check" {
  run_provision fix --fix firewall.disabled
  [ "$status" -eq 0 ]
  # The case above shows that a call of the stand-in reaches this log.
  run grep -q "verify-processes" "$CALLS"
  [ "$status" -eq 1 ]
}

@test "harden mode completes with process findings merged" {
  run_provision harden
  [ "$status" -eq 0 ]
  local j
  j="$(run_json)"
  run sudo jq -r '[.findings[] | select(.source == "processes")] | length' "$j"
  [ "$status" -eq 0 ]
  [ "$output" -ge 1 ]
}

@test "harden mode findings is an array, not an object (UFW entries included)" {
  run_provision harden
  [ "$status" -eq 0 ]
  local j
  j="$(run_json)"
  run sudo jq -r '.findings | type' "$j"
  [ "$status" -eq 0 ]
  [ "$output" = "array" ]
  run sudo jq -r '[.findings[] | select(.source == "ufw")] | length' "$j"
  [ "$status" -eq 0 ]
  [ "$output" -ge 1 ]
}

@test "process findings keep the shared schema fields" {
  run_provision audit
  local j
  j="$(run_json)"
  run sudo jq -r '[.findings[] | select(.source == "processes")][0] | has("id") and has("title") and has("severity") and has("status")' "$j"
  [ "$status" -eq 0 ]
  [ "$output" = "true" ]
}
