#!/usr/bin/env bats
# Tests for the state verify-security-json.sh reports: Falco driver units,
# masked units, the AppArmor complain count (aa-status --complaining prints
# a number, see aa-status(8)) and a failed JSON run that must not be
# swallowed by verify-security.sh.
#
# The tests run the scripts with stubs first in PATH and write only into
# a temp directory.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  OUT="$STUB/report.json"
  TABLE="$STUB/units.table"
  : > "$TABLE"
  local cmd
  for cmd in sshd sysctl apt-config; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # systemctl stub driven by a table: "unit load enabled active".
  # load: loaded | notfound; enabled: the is-enabled word; active: active | inactive.
  # A unit that is not in the table is loaded, enabled and active.
  cat > "$STUB/systemctl" <<'EOF'
#!/usr/bin/env bash
sub="$1"
unit="${!#}"
line="$(grep "^$unit " "$SYSTEMCTL_TABLE" || true)"
if [ -n "$line" ]; then
  read -r _ load enabled active <<<"$line"
else
  load=loaded enabled=enabled active=active
fi
case "$sub" in
  list-unit-files) [ "$load" = loaded ] ;;
  is-enabled)
    echo "$enabled"
    case "$enabled" in enabled | static | alias | indirect) exit 0 ;; *) exit 1 ;; esac
    ;;
  is-active) [ "$active" = active ] ;;
  *) exit 0 ;;
esac
EOF
  chmod +x "$STUB/systemctl"
  export SYSTEMCTL_TABLE="$TABLE"
}

teardown() {
  rm -rf "$STUB"
}

unit() { printf '%s %s %s %s\n' "$1" "$2" "$3" "$4" >> "$TABLE"; }

run_verify_json() {
  # No recorded profile: what an earlier test left in
  # /etc/default/linux-setup must not decide whether Falco is expected.
  run env -u LS_PROFILE PATH="$STUB:$PATH" LS_DEFAULTS_FILE="$STUB/no-defaults" \
    bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
}

stub_aa_status() {
  local complaining="$1"
  cat > "$STUB/aa-status" <<EOF
#!/usr/bin/env bash
case "\$1" in
  --enabled) exit 0 ;;
  --complaining) echo "$complaining" ;;
esac
exit 0
EOF
  chmod +x "$STUB/aa-status"
}

# ---------- AppArmor: --complaining prints a number ----------

@test "AppArmor: a complaining count of 0 raises no complain finding" {
  stub_aa_status 0
  run_verify_json
  run jq -r '[.findings[] | select(.id == "apparmor.complain_profiles")] | length' "$OUT"
  [ "$output" = "0" ]
}

@test "AppArmor: the complain finding reports the printed number" {
  stub_aa_status 3
  run_verify_json
  run jq -r '.findings[] | select(.id == "apparmor.complain_profiles") | .title' "$OUT"
  [ "$output" = "3 profiles in complain mode" ]
}

# ---------- Services: masked, not installed, Falco drivers ----------

@test "services: Falco counts as running when one driver is active and another is masked" {
  unit falco.service notfound - -
  unit falco-bpf.service loaded masked inactive
  unit falco-modern-bpf.service loaded enabled active
  run_verify_json
  run jq -r '.services.stopped | join(",")' "$OUT"
  [ "$output" = "" ]
  run jq -r '.services.running | join(",")' "$OUT"
  [[ "$output" == *"falco-modern-bpf.service"* ]]
  run jq -r '.commands.enable_services | join(",")' "$OUT"
  [ "$output" = "" ]
}

@test "services: Falco with no active driver is stopped once, not once per driver" {
  unit falco.service loaded enabled inactive
  unit falco-bpf.service loaded masked inactive
  unit falco-modern-bpf.service loaded disabled inactive
  run_verify_json
  run jq -r '[.services.stopped[] | select(startswith("falco"))] | length' "$OUT"
  [ "$output" = "1" ]
  # the installed driver that is enabled is the one to start, never the masked one
  run jq -r '.commands.enable_services | join(",")' "$OUT"
  [[ "$output" == *"falco.service"* ]]
  [[ "$output" != *"falco-bpf.service"* ]]
}

@test "services: a masked unit is not reported as stopped" {
  unit auditd.service loaded masked inactive
  run_verify_json
  run jq -r '[.services.stopped[] | select(. == "auditd.service")] | length' "$OUT"
  [ "$output" = "0" ]
  run jq -r '.services.masked | join(",")' "$OUT"
  [ "$output" = "auditd.service" ]
}

@test "services: an installed inactive unit is still reported as stopped" {
  unit fail2ban.service loaded disabled inactive
  run_verify_json
  run jq -r '[.services.stopped[] | select(. == "fail2ban.service")] | length' "$OUT"
  [ "$output" = "1" ]
  run jq -r '.commands.enable_services | join(",")' "$OUT"
  [[ "$output" == *"sudo systemctl enable fail2ban.service"* ]]
}

# ---------- verify-security.sh must not swallow a failed JSON run ----------

@test "verify-security.sh fails when the JSON script cannot run (library missing)" {
  mkdir -p "$STUB/lib"
  cp "$REPO_ROOT/scripts/verify-security.sh" "$REPO_ROOT/scripts/verify-security-json.sh" "$STUB/lib/"
  # a stale report from an earlier run must not make the run look good
  echo '{"findings": []}' > "$OUT"
  run env PATH="$STUB:$PATH" LS_SECURITY_REPORT="$OUT" bash "$STUB/lib/verify-security.sh"
  # verify-security.sh: exit 2 when the JSON script exits 0 or 1 without a
  # fresh report; the JSON script stops at the missing common.sh.
  [ "$status" -eq 2 ]
  [[ "$output" == *"common.sh"* ]]
  [[ "$output" == *"did not write a fresh report"* ]]
}
