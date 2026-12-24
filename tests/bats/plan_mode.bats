#!/usr/bin/env bats
# Tests for issue #86 (phase A): read-only plan mode in provision-security.sh.
# The plan is the preview report the GUI/CLI shows before asking consent.
# TDD: written before the implementation. Runs WITHOUT root.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  FIXTURE="$(mktemp -d)"
  PLAN="$FIXTURE/plan.json"
}

teardown() {
  rm -rf "$FIXTURE"
}

run_plan() {
  run env LS_PLAN_OUT="$PLAN" bash "$REPO_ROOT/scripts/provision-security.sh" plan "$@"
}

@test "plan mode runs without root and emits valid JSON" {
  run_plan
  [ "$status" -eq 0 ]
  jq -e '.mode == "plan" and (.actions | type == "array")' "$PLAN"
}

@test "plan records the selected profile" {
  run_plan --profile server
  [ "$status" -eq 0 ]
  run jq -r '.profile' "$PLAN"
  [ "$output" = "server" ]
}

@test "plan lists config actions with create/update/unchanged" {
  run_plan
  [ "$status" -eq 0 ]
  run jq -r '[.actions[] | select(.type == "config")] | length' "$PLAN"
  [ "$output" -ge 4 ]
  # Each is one of the three, whatever state other test files left in /etc.
  run jq -r '[.actions[] | select(.type == "config") | .action
              | select(. != "create" and . != "update" and . != "unchanged")] | length' "$PLAN"
  [ "$output" = "0" ]
}

# The action of the config whose destination is $1, from the plan in $PLAN.
config_action() {
  jq -r --arg dst "$1" '.actions[] | select(.type == "config" and .target == $dst) | .action' "$PLAN"
}

@test "plan tells create, unchanged and update apart by the destination file" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "writes below /etc, only on the CI runner"
  local src="$REPO_ROOT/security/config/sysctl-hardening.conf"
  local dst=/etc/sysctl.d/99-linux-setup.conf
  sudo rm -f "$dst"
  run_plan
  [ "$status" -eq 0 ]
  [ "$(config_action "$dst")" = "create" ]
  sudo install -D -m 0644 "$src" "$dst"
  run_plan
  [ "$status" -eq 0 ]
  [ "$(config_action "$dst")" = "unchanged" ]
  echo "# changed by the test" | sudo tee -a "$dst" >/dev/null
  run_plan
  [ "$status" -eq 0 ]
  [ "$(config_action "$dst")" = "update" ]
  sudo rm -f "$dst"
}

@test "plan lists package install actions only for missing packages" {
  run_plan
  [ "$status" -eq 0 ]
  run jq -r '.actions[] | select(.type == "package") | .target' "$PLAN"
  [ "$status" -eq 0 ]
  local pkgs="$output" p
  # An empty list runs the loop zero times and passes without checking
  # anything. The CI runner lacks packages of the default plan (neither
  # falco nor aide is installed there), so the list is not empty on it.
  [ -n "$pkgs" ]
  # every listed package must actually be missing on this system
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if command -v dpkg >/dev/null 2>&1; then
      run dpkg -s "$p"
      [ "$status" -ne 0 ]
    fi
  done <<<"$pkgs"
}

@test "server plan includes egress deny and allowlist actions" {
  run_plan --profile server
  [ "$status" -eq 0 ]
  run jq -r '[.actions[] | select(.type == "firewall" and (.detail | contains("deny outgoing")))] | length' "$PLAN"
  [ "$output" -ge 1 ]
  run jq -r '[.actions[] | select(.type == "firewall" and (.detail | contains("allow out")))] | length' "$PLAN"
  [ "$output" -ge 3 ]
}

@test "minimal plan excludes falco and aide actions" {
  run_plan --profile minimal
  [ "$status" -eq 0 ]
  run jq -r '[.actions[] | select(.target | test("falco|aide"))] | length' "$PLAN"
  [ "$output" = "0" ]
}

@test "plan changes nothing on the system" {
  # Other harden tests may have created these files already; the invariant
  # is that plan leaves the state exactly as it was.
  local f
  for f in /etc/sysctl.d/99-linux-setup.conf /etc/ssh/sshd_config.d/00-linux-setup.conf; do
    if [[ -f "$f" ]]; then
      cp -a "$f" "$FIXTURE/$(basename "$f").before"
    fi
  done
  run_plan
  [ "$status" -eq 0 ]
  for f in /etc/sysctl.d/99-linux-setup.conf /etc/ssh/sshd_config.d/00-linux-setup.conf; do
    if [[ -f "$FIXTURE/$(basename "$f").before" ]]; then
      cmp "$FIXTURE/$(basename "$f").before" "$f"
    else
      [ ! -f "$f" ]
    fi
  done
}

@test "plan rejects unknown profiles" {
  run_plan --profile nope
  # die() in provision-security.sh: exit 1 with the reason
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unknown profile: nope"* ]]
}

# The actions of the plan in $PLAN of the type $1, as "action target" lines.
plan_actions_of() {
  jq -r --arg type "$1" '.actions[] | select(.type == $type) | "\(.action) \(.target)"' "$PLAN"
}

@test "plan names the steps harden runs only when needed and the scans it leaves to audit (issue #151)" {
  run_plan
  [ "$status" -eq 0 ]
  # Lynis and chkrootkit are packages harden installs, never a step it runs.
  run jq -r '[.actions[] | select((.target | test("lynis|chkrootkit"))
              and .type != "package" and .action != "not-run")] | length' "$PLAN"
  [ "$output" = "0" ]
  [ "$(plan_actions_of scan)" = "$(printf 'not-run lynis\nnot-run chkrootkit')" ]
  [ "$(plan_actions_of package-lists)" = "conditional apt update" ]
  run jq -r '.actions[] | select(.type == "package-lists") | .detail' "$PLAN"
  [[ "$output" == *"older than 6 hours"* ]]
  [ "$(plan_actions_of database | grep rkhunter)" = "conditional rkhunter-properties" ]
}

@test "plan does not stop at a UFW sysctl file it cannot read" {
  # The plan runs without root; the consent of every harden depends on it.
  local conf="$FIXTURE/ufw-sysctl.conf"
  printf 'net/ipv4/conf/all/log_martians=0\n' > "$conf"
  chmod 000 "$conf"
  if [ -r "$conf" ]; then
    chmod 600 "$conf"
    skip "this user reads a file without permission (root)"
  fi
  run env LS_PLAN_OUT="$PLAN" LS_UFW_SYSCTL_CONF="$conf" \
    bash "$REPO_ROOT/scripts/provision-security.sh" plan
  chmod 600 "$conf"
  [ "$status" -eq 0 ]
  jq -e '.mode == "plan" and (.actions | type == "array")' "$PLAN"
  # What it could not read it does not plan to change.
  run jq -r --arg dst "$conf" '[.actions[] | select(.target == $dst)] | length' "$PLAN"
  [ "$output" = "0" ]
}

@test "plan names the keys of a readable UFW sysctl file that the baseline would change" {
  local conf="$FIXTURE/ufw-sysctl.conf"
  printf 'net/ipv4/conf/all/log_martians=0\n' > "$conf"
  run env LS_PLAN_OUT="$PLAN" LS_UFW_SYSCTL_CONF="$conf" \
    bash "$REPO_ROOT/scripts/provision-security.sh" plan
  [ "$status" -eq 0 ]
  run jq -r --arg dst "$conf" '.actions[] | select(.target == $dst) | .action + " " + .detail' "$PLAN"
  [[ "$output" == "update "*"net.ipv4.conf.all.log_martians"* ]]
}
