#!/usr/bin/env bats
# What an audit takes over from Lynis. Lynis is replaced by a stub that
# leaves the two files the real tool leaves as root: /var/log/lynis.log
# and /var/log/lynis-report.dat, in the shape Lynis 3.1.6 writes them
# (include/functions: ReportWarning and ReportSuggestion write
# "warning[]=ID|message|details|solution|" to the report file and a prose
# line to the log; the report file is created anew by every run).
# Runs as root on the disposable CI runner; skipped everywhere else,
# because it writes below /var/log.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit sshd sysctl curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"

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

  # One warning and twelve suggestions, as Lynis reports them.
  cat > "$STUB/lynis-report.dat" <<'EOF'
# Lynis Report
report_version_major=1
report_version_minor=0
report_datetime_start=2026-12-22 12:05:01
lynis_version=3.1.6
os=Linux
warning[]=KRNL-5830|Reboot of system is most likely needed||text:reboot|
suggestion[]=LYNIS|This release is more than 4 months old. Check the website or GitHub to see if there is an update available.|-|-|
suggestion[]=BOOT-5122|Set a password on GRUB boot loader to prevent altering boot configuration (e.g. boot in single user mode without password)|-|-|
suggestion[]=AUTH-9230|Configure password hashing rounds in /etc/login.defs|-|-|
suggestion[]=FILE-6310|To decrease the impact of a full /home file system, place /home on a separate partition|-|-|
suggestion[]=FILE-7524|Consider restricting file permissions|/etc/cron.d/"odd" \name|text:Use chmod to change file permissions|
suggestion[]=PKGS-7370|Install debsums utility for the verification of packages with known good database.|-|-|
suggestion[]=NETW-3200|Determine if protocol 'dccp' is really needed on this system|-|-|
suggestion[]=NETW-3200|Determine if protocol 'sctp' is really needed on this system|-|-|
suggestion[]=HRDN-7230|Harden the system by installing at least one malware scanner, to perform periodic file system scans|-|Install a tool like rkhunter, chkrootkit, OSSEC, Wazuh|
suggestion[]=ACCT-9622|Enable process accounting|-|-|
suggestion[]=TOOL-5002|Determine if automation tools are present for system management|-|-|
suggestion[]=HRDN-7222|Harden compilers like restricting access to root user only|-|-|
lynis_tests_done=265
hardening_index=71
EOF
  cat > "$STUB/lynis.log" <<'EOF'
2026-12-22 12:05:01 Starting Lynis 3.1.6 with PID 4242, build date 2025-07-03
2026-12-22 12:05:13 Warning: Reboot of system is most likely needed [test:KRNL-5830] [details:] [solution:text:reboot]
2026-12-22 12:05:14 Suggestion: Configure password hashing rounds in /etc/login.defs [test:AUTH-9230] [details:-] [solution:-]
2026-12-22 12:05:20 Lynis ended successfully.
EOF

  # lynis: leaves its two files, unless the test made it fail first.
  cat > "$STUB/lynis" <<EOF
#!/usr/bin/env bash
echo "lynis \$*" >> "$CALLS"
if [ -f "$STUB/lynis.fails" ]; then
  exit 1
fi
cp "$STUB/lynis.log" /var/log/lynis.log
cp "$STUB/lynis-report.dat" /var/log/lynis-report.dat
exit 0
EOF
  chmod +x "$STUB/lynis"
  sudo rm -f /var/log/lynis.log /var/log/lynis-report.dat
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  sudo rm -f /var/log/lynis.log /var/log/lynis-report.dat
  rm -rf "$STUB"
}

# Runs an audit and leaves the path of that run's JSON in $RUN_JSON,
# taken from the run's own output and not from the newest file around.
audit() {
  run sudo env PATH="$STUB:$PATH" LS_VERIFY_PROCESSES="$PROC_STUB" \
    bash "$REPO_ROOT/scripts/provision-security.sh" audit
  [ "$status" -eq 0 ]
  RUN_JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$RUN_JSON" ]
}

lynis_findings() {
  sudo jq -c '[.findings // [] | .[] | select(.source == "lynis")]' "$RUN_JSON"
}

@test "an audit takes over the warnings and suggestions Lynis reported" {
  audit
  grep -q "^lynis audit system" "$CALLS"
  # 1 warning, 10 of the 12 suggestions, 1 note about the other 2.
  [ "$(lynis_findings | jq 'length')" -eq 12 ]
}

@test "a Lynis warning becomes a high finding under its test id" {
  audit
  local warning
  warning="$(lynis_findings | jq -c '[.[] | select(.severity == "high")]')"
  [ "$(jq 'length' <<<"$warning")" -eq 1 ]
  [ "$(jq -r '.[0].id' <<<"$warning")" = "lynis.KRNL-5830" ]
  [ "$(jq -r '.[0].title' <<<"$warning")" = "Reboot of system is most likely needed" ]
  [ "$(jq -r '.[0].status' <<<"$warning")" = "unfixed" ]
  [ "$(jq -r '.[0].solution' <<<"$warning")" = "text:reboot" ]
  # Lynis gave no details for it: the key is left out, not set to "".
  [ "$(jq '.[0] | has("detail")' <<<"$warning")" = "false" ]
}

@test "the first ten Lynis suggestions become medium findings, in Lynis' order" {
  audit
  local ids
  ids="$(lynis_findings | jq -r '[.[] | select(.severity == "medium") | .id] | join(" ")')"
  [ "$ids" = "lynis.LYNIS lynis.BOOT-5122 lynis.AUTH-9230 lynis.FILE-6310 lynis.FILE-7524 lynis.PKGS-7370 lynis.NETW-3200 lynis.NETW-3200 lynis.HRDN-7230 lynis.ACCT-9622" ]
}

@test "the suggestions that are not listed are counted, not dropped" {
  audit
  local note
  note="$(lynis_findings | jq -c '[.[] | select(.id == "lynis.suggestions_not_listed")]')"
  [ "$(jq 'length' <<<"$note")" -eq 1 ]
  [ "$(jq -r '.[0].severity' <<<"$note")" = "low" ]
  [ "$(jq -r '.[0].title' <<<"$note")" = "2 more Lynis suggestions are not listed here, see /var/log/lynis-report.dat" ]
}

@test "a report with ten suggestions or fewer gets no note about more" {
  grep -v -e '^suggestion\[\]=TOOL-5002' -e '^suggestion\[\]=HRDN-7222' "$STUB/lynis-report.dat" > "$STUB/ten.dat"
  mv "$STUB/ten.dat" "$STUB/lynis-report.dat"
  audit
  [ "$(lynis_findings | jq '[.[] | select(.severity == "medium")] | length')" -eq 10 ]
  [ "$(lynis_findings | jq '[.[] | select(.id == "lynis.suggestions_not_listed")] | length')" -eq 0 ]
}

@test "quotes and a backslash in Lynis' text arrive unchanged" {
  audit
  local finding
  finding="$(lynis_findings | jq -c '[.[] | select(.id == "lynis.FILE-7524")][0]')"
  [ "$(jq -r '.title' <<<"$finding")" = "Consider restricting file permissions" ]
  [ "$(jq -r '.detail' <<<"$finding")" = '/etc/cron.d/"odd" \name' ]
  [ "$(jq -r '.solution' <<<"$finding")" = "text:Use chmod to change file permissions" ]
}

@test "the report for the user lists the Lynis findings" {
  audit
  local report
  report="$(getent passwd "$(id -un)" | cut -d: -f6)/linux-setup-report/latest.md"
  grep -qF "**[HIGH]** Reboot of system is most likely needed (lynis.KRNL-5830)" "$report"
  grep -qF "**[MEDIUM]** Enable process accounting (lynis.ACCT-9622)" "$report"
}

@test "an audit says so when Lynis left no report in this run" {
  # An older report is still there; this run's Lynis fails before writing.
  sudo cp "$STUB/lynis-report.dat" /var/log/lynis-report.dat
  sudo touch -d '2020-01-01 00:00:00' /var/log/lynis-report.dat
  touch "$STUB/lynis.fails"
  audit
  # Nothing of the old report is taken over, and the gap is a finding.
  [ "$(lynis_findings | jq -r '[.[].id] | join(" ")')" = "lynis.no_report" ]
  [ "$(lynis_findings | jq -r '.[0].severity')" = "medium" ]
}

@test "an audit says so when Lynis left no report at all" {
  touch "$STUB/lynis.fails"
  audit
  [ "$(lynis_findings | jq -r '[.[].id] | join(" ")')" = "lynis.no_report" ]
}
