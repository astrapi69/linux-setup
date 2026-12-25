#!/usr/bin/env bats
# The firewall in verify-security-json.sh, the check behind the daily
# timer: a UFW that is installed and not active is a finding, under the
# id the fix firewall.disabled belongs to.
#
# `ufw status` prints "Status: active" or "Status: inactive" for root
# (ufw 0.36.2, backend_iptables.py) and the error "You need to be root to
# run this script" for everyone else (backend.py); the ufw stub prints
# what the test chose.
# Every other check is given a clean state, so the exit code tells what
# the firewall check contributed. The tests write only into a temp
# directory.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  OUT="$STUB/report.json"
  : > "$STUB/sysctl-baseline.conf"
  local cmd
  # Every unit is installed and running, every package installed, an SSH
  # server whose configuration meets the baseline, no sysctl key to
  # compare.
  for cmd in systemctl sysctl apt-get; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nprintf "permitrootlogin no\\npasswordauthentication no\\nmaxauthtries 3\\nx11forwarding no\\n"\n' > "$STUB/sshd"
  chmod +x "$STUB/sshd"
  cat > "$STUB/dpkg" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "-s" ]; then
  printf 'Package: %s\nStatus: install ok installed\nVersion: 1.0\n' "$2"
fi
exit 0
EOF
  cat > "$STUB/apt-config" <<'EOF'
#!/usr/bin/env bash
# apt-config dump <key>
printf '%s "1";\n' "$2"
EOF
  cat > "$STUB/aa-status" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  --enabled) exit 0 ;;
  --complaining) echo 0 ;;
esac
exit 0
EOF
  chmod +x "$STUB/dpkg" "$STUB/apt-config" "$STUB/aa-status"
}

teardown() {
  rm -rf "$STUB"
}

# ufw stub: "status" prints $1 and exits with $2.
stub_ufw() {
  cat > "$STUB/ufw" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "status" ]; then
  printf '%s\n' "$1"
  exit $2
fi
exit 0
EOF
  chmod +x "$STUB/ufw"
}

run_verify_json() {
  # No report of an AIDE check or a compliance scan that an earlier test
  # may have left on the machine.
  run env -u LS_PROFILE PATH="$STUB:$PATH" LS_DEFAULTS_FILE="$STUB/no-defaults" \
    LS_SYSCTL_CONF="$STUB/sysctl-baseline.conf" \
    LS_AIDE_REPORT="$STUB/no-aide-report.json" LS_AIDE_SYSTEM_REPORT="$STUB/no-aide-report.json" \
    LS_COMPLIANCE_REPORT="$STUB/no-compliance-report.json" \
    bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
}

# The findings of this report with the id $1, as a JSON array.
finding() {
  jq -c --arg id "$1" '[.findings[] | select(.id == $id)]' "$OUT"
}

@test "an active firewall is no finding" {
  stub_ufw "Status: active" 0
  run_verify_json
  [ "$status" -eq 0 ]
  [ "$(jq '.findings | length' "$OUT")" -eq 0 ]
}

@test "a firewall that is installed and not active is a high finding" {
  stub_ufw "Status: inactive" 0
  run_verify_json
  [ "$status" -eq 1 ]
  local found
  found="$(finding firewall.disabled)"
  [ "$(jq 'length' <<<"$found")" -eq 1 ]
  [ "$(jq -r '.[0].title' <<<"$found")" = "UFW firewall is not active" ]
  [ "$(jq -r '.[0].severity' <<<"$found")" = "high" ]
  [ "$(jq -r '.[0].status' <<<"$found")" = "unfixed" ]
  [ "$(jq -r '.[0].source' <<<"$found")" = "ufw" ]
  # It is the only finding of this run.
  [ "$(jq '.findings | length' "$OUT")" -eq 1 ]
}

@test "the firewall finding is the one provision-security.sh records" {
  # One finding for one fact, whoever looked: same id, title, severity and
  # source in both scripts.
  stub_ufw "Status: inactive" 0
  run_verify_json
  local recorded
  recorded="$(grep -o '{"id":"firewall.disabled"[^}]*}' "$REPO_ROOT/scripts/provision-security.sh" | head -n 1)"
  [ -n "$recorded" ]
  [ "$(finding firewall.disabled | jq -cS '.[0]')" = "$(jq -cS '.' <<<"$recorded")" ]
}

@test "a firewall state that cannot be read is no finding" {
  stub_ufw "ERROR: You need to be root to run this script" 1
  run_verify_json
  [ "$status" -eq 0 ]
  [ "$(finding firewall.disabled | jq 'length')" -eq 0 ]
}
