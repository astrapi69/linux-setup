#!/usr/bin/env bats
# What an audit and a harden run take over from the baseline check
# (verify-security-json.sh): its findings belong into the run's JSON, the
# one the report, the backend and the GUI read.
#
# The baseline check is replaced by a stand-in that writes the report the
# test prepared to the path it is given (--json-out), as the real script
# does, and exits with the code the test chose (0 nothing found, 1
# findings, 2 and above: it did not finish). One case runs the real
# script.
# Runs as root on the disposable CI runner; skipped everywhere else,
# because it writes below /var/log and harden installs below /etc.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get systemctl rkhunter chkrootkit lynis sshd sysctl curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  # ufw: inactive, so the run itself records firewall.disabled.
  cat > "$STUB/ufw" <<EOF
#!/usr/bin/env bash
echo "ufw \$*" >> "$CALLS"
if [ "\$1" = "status" ]; then echo "Status: inactive"; fi
exit 0
EOF
  chmod +x "$STUB/ufw"

  # The process check is not under test here: no findings, exit 0.
  PROC_STUB="$STUB/verify-processes-stub.sh"
  cat > "$PROC_STUB" <<'EOF'
#!/usr/bin/env bash
out=""
while [[ $# -gt 0 ]]; do
  case "$1" in --json-out) out="$2"; shift 2 ;; *) shift ;; esac
done
printf '{"source":"processes","checked":0,"findings":[]}\n' > "$out"
EOF
  chmod +x "$PROC_STUB"

  # The stand-in for the baseline check.
  BASELINE="$STUB/verify-baseline.sh"
  BASELINE_REPORT="$STUB/baseline-report.json"
  BASELINE_RC="$STUB/baseline.rc"
  cat > "$BASELINE" <<EOF
#!/usr/bin/env bash
echo "verify-baseline \$* LS_PROFILE=\${LS_PROFILE:-}" >> "$CALLS"
out=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in --json-out) out="\$2"; shift 2 ;; *) shift ;; esac
done
if [ -f "$BASELINE_REPORT" ]; then cp "$BASELINE_REPORT" "\$out"; fi
exit "\$(cat "$BASELINE_RC")"
EOF
  chmod +x "$BASELINE"
  echo 1 > "$BASELINE_RC"
  cat > "$BASELINE_REPORT" <<'EOF'
{
  "os": "ubuntu",
  "services": {"running": [], "stopped": ["auditd.service"], "masked": [], "not_installed": []},
  "findings": [
    {"id": "sysctl.kernel.dmesg_restrict", "title": "sysctl kernel.dmesg_restrict=0 (expected 1)", "severity": "medium", "status": "unfixed", "source": "sysctl"},
    {"id": "service.not_running.auditd.service", "title": "auditd.service is installed but not running", "severity": "high", "status": "unfixed", "source": "services"},
    {"id": "firewall.disabled", "title": "UFW firewall is not active", "severity": "high", "status": "unfixed", "source": "ufw"}
  ]
}
EOF
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  sudo rm -f /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
  sudo rm -f /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf
  sudo rm -f /etc/systemd/system/linux-setupd.service
  sudo rm -rf /usr/local/lib/linux-setup/backend
  rm -rf "$STUB"
}

# Runs provision-security.sh with the stand-in and leaves the path of that
# run's JSON in $RUN_JSON, taken from the run's own output.
provision() {
  run sudo env PATH="$STUB:$PATH" LS_VERIFY_PROCESSES="$PROC_STUB" LS_VERIFY_BASELINE="$BASELINE" \
    bash "$REPO_ROOT/scripts/provision-security.sh" "$@"
  [ "$status" -eq 0 ]
  RUN_JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$RUN_JSON" ]
}

# The findings of this run with the id $1, as a JSON array.
finding() {
  sudo jq -c --arg id "$1" '[.findings // [] | .[] | select(.id == $id)]' "$RUN_JSON"
}

baseline_calls() {
  grep -c "^verify-baseline " "$CALLS" || true
}

@test "an audit takes over the findings of the baseline check" {
  provision audit
  [ "$(baseline_calls)" -eq 1 ]
  local sysctl service
  sysctl="$(finding sysctl.kernel.dmesg_restrict)"
  [ "$(jq 'length' <<<"$sysctl")" -eq 1 ]
  [ "$(jq -r '.[0].title' <<<"$sysctl")" = "sysctl kernel.dmesg_restrict=0 (expected 1)" ]
  [ "$(jq -r '.[0].severity' <<<"$sysctl")" = "medium" ]
  [ "$(jq -r '.[0].source' <<<"$sysctl")" = "sysctl" ]
  service="$(finding service.not_running.auditd.service)"
  [ "$(jq 'length' <<<"$service")" -eq 1 ]
  [ "$(jq -r '.[0].severity' <<<"$service")" = "high" ]
  # The findings array stays an array of objects with an id each.
  [ "$(sudo jq '[.findings[] | select(type != "object" or (has("id") | not))] | length' "$RUN_JSON")" -eq 0 ]
}

@test "a harden run takes them over too and names the profile it applied" {
  # No virtual environment and no download for the daemon in this run.
  printf '#!/usr/bin/env bash\necho "python3 $*" >> "%s"\nexit 0\n' "$CALLS" > "$STUB/python3"
  chmod +x "$STUB/python3"
  provision harden --profile minimal
  [ "$(baseline_calls)" -eq 1 ]
  grep -q "^verify-baseline .* LS_PROFILE=minimal$" "$CALLS"
  [ "$(finding service.not_running.auditd.service | jq 'length')" -eq 1 ]
  # The check comes after the last step of harden that changes the system.
  local last_change check
  last_change="$(grep -n "^systemctl enable --now auditd" "$CALLS" | tail -n 1 | cut -d: -f1)"
  check="$(grep -n "^verify-baseline " "$CALLS" | head -n 1 | cut -d: -f1)"
  [ -n "$last_change" ]
  [ "$last_change" -lt "$check" ]
}

@test "a finding the run recorded itself is not added a second time" {
  provision audit
  [ "$(finding firewall.disabled | jq 'length')" -eq 1 ]
}

@test "a baseline check that did not finish is a finding and the run goes on" {
  rm -f "$BASELINE_REPORT"
  echo 2 > "$BASELINE_RC"
  provision audit
  [ "$(baseline_calls)" -eq 1 ]
  local failed
  failed="$(finding baseline.check_failed)"
  [ "$(jq 'length' <<<"$failed")" -eq 1 ]
  [ "$(jq -r '.[0].status' <<<"$failed")" = "unfixed" ]
  [ "$(jq -r '.[0].source' <<<"$failed")" = "baseline" ]
}

@test "a baseline check that exits with findings but left no report is a finding too" {
  rm -f "$BASELINE_REPORT"
  echo 1 > "$BASELINE_RC"
  provision audit
  [ "$(finding baseline.check_failed | jq 'length')" -eq 1 ]
}

@test "a baseline check without findings adds nothing" {
  printf '{"findings": []}\n' > "$BASELINE_REPORT"
  echo 0 > "$BASELINE_RC"
  provision audit
  [ "$(baseline_calls)" -eq 1 ]
  [ "$(finding baseline.check_failed | jq 'length')" -eq 0 ]
  [ "$(sudo jq '[.findings // [] | .[] | select(.source == "sysctl" or .source == "services")] | length' "$RUN_JSON")" -eq 0 ]
}

@test "a fix run does not run the baseline check" {
  provision fix --fix lynis.KRNL-5830
  [ "$(baseline_calls)" -eq 0 ]
}

@test "an audit with the real baseline check reports the sysctl deviations" {
  # No stand-in: the sysctl stub prints no value, so every key of the
  # baseline deviates for the real verify-security-json.sh.
  run sudo env PATH="$STUB:$PATH" LS_VERIFY_PROCESSES="$PROC_STUB" \
    bash "$REPO_ROOT/scripts/provision-security.sh" audit
  [ "$status" -eq 0 ]
  RUN_JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$RUN_JSON" ]
  [ "$(sudo jq '[.findings // [] | .[] | select(.source == "sysctl")] | length' "$RUN_JSON")" -gt 0 ]
  [ "$(finding baseline.check_failed | jq 'length')" -eq 0 ]
}
