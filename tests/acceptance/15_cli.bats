#!/usr/bin/env bats
# Phase 4, the CLI as installed (#110, #78): poetry install, then the
# subcommands of the reference table (docs/wiki/CLI-&-Script-Reference.md,
# "Unified CLI"), each doing what its row says. Poetry itself is installed
# by the workflow before this file (the wiki assumes it).
# The reference says audit, harden, fix and rollback "need root" and does
# not say how to run the Poetry entry point as root; the cases run it as
# sudo <the virtual environment's bin>/linux-setup (assumption, in the
# README). Everything else runs as the runner's user with poetry run.
# With --json the reference promises one JSON document on standard
# output; a missing report gives {"findings": [], "info": ...}, one that is
# not JSON {"findings": [], "error": ...}. Both have a findings array, so
# AC-4.4 also asserts that neither came back.

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  # The limit of each case in seconds (bats 1.8.0 and later): poetry
  # install, and a harden through the CLI.
  export BATS_TEST_TIMEOUT=5400
}

setup() {
  load helpers
  acceptance_guard
  acc_init
}

# cli <args>...: poetry run linux-setup as the runner's user, from the clone.
cli() {
  (cd "$REPO_ROOT" && timeout --kill-after=30 "$ACC_LIMIT_AUDIT" poetry run linux-setup "$@")
}

# root_cli <args>...: the same entry point as root, ended at
# ACC_LIMIT_HARDEN seconds (timeout(1) between sudo and the CLI, so that
# it can end root's children).
root_cli() {
  (cd "$REPO_ROOT" && sudo timeout --kill-after=60 "$ACC_LIMIT_HARDEN" "$(cat "$ACC_DIR/state/cli-bin")/linux-setup" "$@")
}

@test "AC-4.1: poetry install, then linux-setup --help offers every subcommand of the reference table" {
  local sub rc=0
  (cd "$REPO_ROOT" && timeout --kill-after=60 "$ACC_LIMIT_AUDIT" poetry install) > "$ACC_DIR/logs/poetry-install.log" 2>&1 || rc=$?
  tail -n 20 "$ACC_DIR/logs/poetry-install.log"
  [ "$rc" -eq 0 ]
  acc_poetry_bin > "$ACC_DIR/state/cli-bin"
  [ -x "$(cat "$ACC_DIR/state/cli-bin")/linux-setup" ]
  run cli --help
  echo "$output"
  [ "$status" -eq 0 ]
  for sub in audit plan harden fix processes compliance rollback config latest; do
    [[ "$output" =~ (^|[^a-z-])$sub([^a-z-]|$) ]]
    cli "$sub" --help > /dev/null
  done
}

@test "AC-4.2: plan --json and audit from the CLI; harden without a terminal refuses without --yes and changes nothing, runs with it" {
  local rc=0 out="$ACC_DIR/state/cli-plan.json"
  cli plan --json > "$out"
  jq -e '.mode == "plan" and (.actions | length > 0)' "$out"
  root_cli audit --quick > "$ACC_DIR/logs/cli-audit.log" 2>&1 || rc=$?
  [ "$rc" -eq 0 ]
  acc_config_snapshot "$ACC_DIR/state/cli-harden-before.sha256"
  rc=0
  root_cli harden < /dev/null > "$ACC_DIR/logs/cli-harden-no-yes.log" 2>&1 || rc=$?
  cat "$ACC_DIR/logs/cli-harden-no-yes.log"
  [ "$rc" -eq 2 ]
  grep -qF 'consent needs a terminal on standard input, or --yes; nothing was changed.' "$ACC_DIR/logs/cli-harden-no-yes.log"
  acc_config_snapshot "$ACC_DIR/state/cli-harden-after.sha256"
  acc_diff "$ACC_DIR/state/cli-harden-before.sha256" "$ACC_DIR/state/cli-harden-after.sha256"
  rc=0
  root_cli harden --yes < /dev/null > "$ACC_DIR/logs/cli-harden-yes.log" 2>&1 || rc=$?
  tail -n 30 "$ACC_DIR/logs/cli-harden-yes.log"
  [ "$rc" -eq 0 ]
}

@test "AC-4.3: fix firewall.disabled --yes from the CLI turns the firewall on" {
  local rc=0
  sudo ufw disable
  root_cli fix firewall.disabled --yes < /dev/null > "$ACC_DIR/logs/cli-fix.log" 2>&1 || rc=$?
  tail -n 20 "$ACC_DIR/logs/cli-fix.log"
  [ "$rc" -eq 0 ]
  grep -qx 'Status: active' < <(sudo ufw status)
}

@test "AC-4.4: processes --json prints the process check as JSON" {
  local rc=0
  cli processes --json > "$ACC_DIR/state/cli-processes.json" 2> "$ACC_DIR/logs/cli-processes.err" || rc=$?
  acc_note "- linux-setup processes --json: exit $rc (0 no findings, 1 findings)"
  [ "$rc" -le 1 ]
  jq -e '.findings | type == "array"' "$ACC_DIR/state/cli-processes.json"
  jq -e 'has("info") or has("error") | not' "$ACC_DIR/state/cli-processes.json"
}

@test "AC-4.5: compliance --json prints the compliance report as JSON" {
  local rc=0
  cli compliance --json > "$ACC_DIR/state/cli-compliance.json" 2> "$ACC_DIR/logs/cli-compliance.err" || rc=$?
  acc_note "- linux-setup compliance --json: exit $rc"
  jq -e '.findings | type == "array"' "$ACC_DIR/state/cli-compliance.json"
}

@test "AC-4.6: rollback list and restore from the CLI do what rollback.sh does" {
  local b rc=0 list="$ACC_DIR/state/cli-rollback-list"
  root_cli rollback list > "$list"
  (cd "$REPO_ROOT" && sudo bash scripts/rollback.sh --list) > "$ACC_DIR/state/script-rollback-list"
  diff -- "$list" "$ACC_DIR/state/script-rollback-list"
  b="$(grep -E '^sysctl\.conf_|^user\.rules_' "$list" | sort | head -n 1 || true)"
  echo "backup: ${b:-none}"
  [ -n "$b" ]
  root_cli rollback restore "$b" /etc/hostname > "$ACC_DIR/logs/cli-restore-refused.log" 2>&1 || rc=$?
  [ "$rc" -eq 2 ]
  rc=0
  if [[ "$b" == sysctl.conf_* ]]; then
    root_cli rollback restore "$b" /etc/ufw/sysctl.conf || rc=$?
    [ "$rc" -eq 0 ]
    sudo cmp -- "/var/backups/linux-setup/$b" /etc/ufw/sysctl.conf
  else
    root_cli rollback restore "$b" /etc/ufw/user.rules || rc=$?
    [ "$rc" -eq 0 ]
    sudo cmp -- "/var/backups/linux-setup/$b" /etc/ufw/user.rules
  fi
}

@test "AC-4.7: config list, get and set: a value set is read back, a wrong one is refused" {
  local rc=0
  [ "$(cli config set gui.refresh_interval_sec 120)" = "gui.refresh_interval_sec = 120" ]
  [ "$(cli config get gui.refresh_interval_sec)" = 120 ]
  grep -qx 'gui.refresh_interval_sec = 120' < <(cli config list)
  cli config set gui.refresh_interval_sec 1 || rc=$?
  [ "$rc" -eq 2 ]
  [ "$(cli config get gui.refresh_interval_sec)" = 120 ]
}

@test "AC-4.8: latest prints the last run's state as JSON" {
  local rc=0
  cli latest > "$ACC_DIR/state/cli-latest.json" 2> "$ACC_DIR/logs/cli-latest.err" || rc=$?
  cat "$ACC_DIR/logs/cli-latest.err"
  head -c 2000 "$ACC_DIR/state/cli-latest.json"
  [ "$rc" -eq 0 ]
  jq -e 'type == "object"' "$ACC_DIR/state/cli-latest.json"
  acc_note "- linux-setup latest: $(jq -c '{error, mode: (.state.mode // .mode), ts: (.state.ts // .ts)}' "$ACC_DIR/state/cli-latest.json")"
  jq -e '(.error // null) == null' "$ACC_DIR/state/cli-latest.json"
}
