#!/usr/bin/env bats
# AC-2.1: plan runs without root, exits as documented and changes nothing.
# AC-3.4: plan differs per profile as Configuration & Profiles says.
# The command as docs/wiki/Quick-Start.md writes it, from the clone, as the
# runner's user (no sudo).

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  # The limit of each case in seconds (bats 1.8.0 and later): three plans.
  export BATS_TEST_TIMEOUT=900
}

setup() {
  load helpers
  acceptance_guard
  acc_init
}

# plan_of <profile>: run plan for the profile as the runner's user and copy
# the plan it names into the state directory as plan-<profile>.json.
plan_of() {
  local profile="$1" log="$ACC_DIR/logs/plan-$1.log" path rc=0
  (cd "$REPO_ROOT" && timeout "$ACC_LIMIT_SHORT" bash scripts/provision-security.sh plan --profile "$profile") > "$log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "plan --profile $profile exited with $rc" >&2
    return "$rc"
  fi
  # The log colours its lines (ANSI escapes); they are taken off first.
  path="$(sed -e 's/\x1b\[[0-9;]*m//g' "$log" | sed -n 's/.*Plan written to \(.*\) ([0-9]* actions)$/\1/p' | tail -n 1)"
  if [ -z "$path" ]; then
    echo "plan --profile $profile names no plan file" >&2
    return 1
  fi
  cp -- "$path" "$ACC_DIR/state/plan-$profile.json" || return 1
}

@test "AC-2.1: plan for the job's profile runs without root, exits 0 and changes nothing" {
  local before="$ACC_DIR/state/plan-before.sha256" after="$ACC_DIR/state/plan-after.sha256"
  local runs_before="$ACC_DIR/state/plan-runs-before" runs_after="$ACC_DIR/state/plan-runs-after"
  [ "$(id -u)" -ne 0 ]
  acc_config_snapshot "$before"
  acc_run_names "$runs_before"
  run plan_of "$ACC_PROFILE"
  echo "$output"
  cat "$ACC_DIR/logs/plan-$ACC_PROFILE.log"
  [ "$status" -eq 0 ]
  acc_config_snapshot "$after"
  acc_run_names "$runs_after"
  acc_diff "$before" "$after"
  acc_diff "$runs_before" "$runs_after"
  jq -e --arg p "$ACC_PROFILE" '.mode == "plan" and .profile == $p and (.actions | length > 0)' \
    "$ACC_DIR/state/plan-$ACC_PROFILE.json"
}

@test "AC-3.4: the plans of desktop, server and minimal differ as Configuration & Profiles says" {
  local p
  for p in desktop server minimal; do
    plan_of "$p"
  done
  # desktop: Falco and AIDE, outgoing allowed.
  jq -e '[.actions[] | select(.type == "service" and .target == "falco")] | length == 1' "$ACC_DIR/state/plan-desktop.json"
  jq -e '[.actions[] | select(.target == "aide-baseline")] | length == 1' "$ACC_DIR/state/plan-desktop.json"
  jq -e '[.actions[] | select(.type == "firewall" and .detail == "default allow outgoing")] | length == 1' "$ACC_DIR/state/plan-desktop.json"
  jq -e '[.actions[] | select(.type == "firewall" and .detail == "default deny outgoing")] | length == 0' "$ACC_DIR/state/plan-desktop.json"
  # server: Falco and AIDE, outgoing denied except DNS, HTTP, HTTPS, NTP.
  jq -e '[.actions[] | select(.type == "service" and .target == "falco")] | length == 1' "$ACC_DIR/state/plan-server.json"
  jq -e '[.actions[] | select(.target == "aide-baseline")] | length == 1' "$ACC_DIR/state/plan-server.json"
  jq -e '[.actions[] | select(.type == "firewall") | .detail] as $d
    | ["default deny outgoing", "allow out 53", "allow out 80/tcp", "allow out 443/tcp", "allow out 123/udp"]
    | all(. as $x | $d | index($x) != null)' "$ACC_DIR/state/plan-server.json"
  jq -e '[.actions[] | select(.type == "firewall" and .detail == "default allow outgoing")] | length == 0' "$ACC_DIR/state/plan-server.json"
  # minimal: no Falco, no AIDE, outgoing allowed.
  jq -e '[.actions[] | select(.target == "falco" or .target == "aide-baseline" or .target == "/etc/aide/aide.conf" or .target == "/etc/falco/falco_rules.local.yaml")] | length == 0' "$ACC_DIR/state/plan-minimal.json"
  jq -e '[.actions[] | select(.type == "firewall" and .detail == "default allow outgoing")] | length == 1' "$ACC_DIR/state/plan-minimal.json"
}
