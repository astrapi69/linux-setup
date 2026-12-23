#!/usr/bin/env bats
# Units, launchers and the code tree of an earlier layout of this project:
# a weekly audit timer and its service in /etc/systemd/system and the two
# launchers in /usr/bin that its units started. Issue #69 removed that
# design from the repository; these tests are about a system that still
# has it installed. The stand-ins are harmless (ExecStart=/bin/true,
# launchers that exit 0) and systemctl is a stub, so no unit is started or
# stopped. Runs as root on the disposable CI runner; skipped everywhere
# else, because it writes below /etc, /usr/bin and /opt.

EARLIER_FILES=(
  /etc/systemd/system/linux-setup-audit.timer
  /etc/systemd/system/linux-setup-audit.service
  /usr/bin/linux-setup-backend
  /usr/bin/linux-setupd
)
EARLIER_TREE=/opt/linux-setup

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sshd sysctl curl gpg aide augenrules; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # No venv and no pip install, but the real python3 for the report writers.
  printf '#!/usr/bin/env bash\n[ "${1:-}" = "-m" ] && exit 0\nexec /usr/bin/python3 "$@"\n' > "$STUB/python3"
  chmod +x "$STUB/python3"
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  BACKUPS="$STUB/backups"
  PLAN="$STUB/plan.json"
  # The stand-ins, in the shape the earlier unit files had.
  FIXTURES="$STUB/earlier"
  mkdir -p "$FIXTURES"
  printf '[Unit]\nDescription=Weekly Linux Setup audit (stand-in)\n\n[Timer]\nOnCalendar=weekly\nPersistent=true\n\n[Install]\nWantedBy=timers.target\n' \
    > "$FIXTURES/linux-setup-audit.timer"
  printf '[Unit]\nDescription=Run Linux Setup audit (stand-in)\n\n[Service]\nType=oneshot\nExecStart=/bin/true\n' \
    > "$FIXTURES/linux-setup-audit.service"
  printf '#!/bin/sh\nexit 0\n' > "$FIXTURES/linux-setup-backend"
  printf '#!/bin/sh\nexit 0\n' > "$FIXTURES/linux-setupd"
  printf 'marker\n' > "$FIXTURES/tree-marker"
  remove_stand_ins
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  remove_stand_ins
  sudo rm -f /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
  sudo rm -f /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf
  sudo rm -f /etc/systemd/system/linux-setupd.service
  sudo rm -rf /usr/local/lib/linux-setup/backend
  # The backup directory is root's (mode 0700).
  sudo rm -rf "$STUB"
}

remove_stand_ins() {
  sudo rm -f "${EARLIER_FILES[@]}"
  sudo rm -rf "$EARLIER_TREE"
}

install_earlier_units() {
  sudo install -m 0644 -o root -g root "$FIXTURES/linux-setup-audit.timer" /etc/systemd/system/linux-setup-audit.timer
  sudo install -m 0644 -o root -g root "$FIXTURES/linux-setup-audit.service" /etc/systemd/system/linux-setup-audit.service
  sudo install -m 0755 -o root -g root "$FIXTURES/linux-setup-backend" /usr/bin/linux-setup-backend
  sudo install -m 0755 -o root -g root "$FIXTURES/linux-setupd" /usr/bin/linux-setupd
}

install_earlier_tree() {
  sudo install -d -m 0755 -o root -g root "$EARLIER_TREE/backend"
  sudo install -m 0644 -o root -g root "$FIXTURES/tree-marker" "$EARLIER_TREE/backend/marker"
}

# provision <mode> [args] - a run as root through sudo with the stubbed PATH
# and the backups in this test's directory; the path of the run's JSON in
# RUN_JSON, taken from the run's own output.
provision() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" bash "$REPO_ROOT/scripts/provision-security.sh" "$@"
  echo "$output" | tail -n 20
  [ "$status" -eq 0 ]
  RUN_OUTPUT="$output"
  RUN_JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$RUN_JSON" ]
}

# count_findings <id> - how many findings with this id the run recorded.
count_findings() {
  sudo jq --arg id "$1" '[.findings[] | select(.id == $id)] | length' "$RUN_JSON"
}

# The systemctl calls that stopped and disabled a unit of the earlier layout.
earlier_disable_calls() {
  grep -c '^systemctl disable --now linux-setup-audit\.' "$CALLS" || true
}

@test "harden stops, disables, backs up and removes the earlier units and launchers" {
  install_earlier_units
  provision harden --profile minimal
  local f backup
  for f in "${EARLIER_FILES[@]}"; do
    [ ! -e "$f" ]
    [ ! -L "$f" ]
    # The backup holds the file as it was.
    backup="$(sudo find "$BACKUPS" -maxdepth 1 -name "$(basename "$f")_*" -print -quit)"
    [ -n "$backup" ]
    sudo cmp "$FIXTURES/$(basename "$f")" "$backup"
  done
  grep -qx 'systemctl disable --now linux-setup-audit.timer' "$CALLS"
  grep -qx 'systemctl disable --now linux-setup-audit.service' "$CALLS"
  # One reload once the files are gone, before the next systemctl call.
  [ "$(awk 'found { print; exit } /^systemctl disable --now linux-setup-audit\.service$/ { found = 1 }' "$CALLS")" = "systemctl daemon-reload" ]
  [ "$(awk '/^systemctl disable --now linux-setup-audit\.service$/ { found = 1; next }
            found && /^systemctl daemon-reload$/ { n++; next }
            found { exit }
            END { print n + 0 }' "$CALLS")" -eq 1 ]
  [[ "$RUN_OUTPUT" == *"Removing the units and launchers of an earlier layout"* ]]
  [ "$(count_findings setup.earlier_units_present)" -eq 0 ]
}

@test "audit reports the earlier units and launchers and changes nothing" {
  install_earlier_units
  provision audit
  local f
  for f in "${EARLIER_FILES[@]}"; do
    sudo cmp "$FIXTURES/$(basename "$f")" "$f"
  done
  [ "$(earlier_disable_calls)" -eq 0 ]
  run sudo test -e "$BACKUPS"
  [ "$status" -ne 0 ]
  [ "$(count_findings setup.earlier_units_present)" -eq 1 ]
  local finding
  finding="$(sudo jq -c '.findings[] | select(.id == "setup.earlier_units_present")' "$RUN_JSON")"
  [ "$(jq -r '.severity + " " + .status + " " + .source' <<<"$finding")" = "high unfixed setup" ]
  for f in "${EARLIER_FILES[@]}"; do
    [[ "$(jq -r '.title' <<<"$finding")" == *"$f"* ]]
  done
  [[ "$(jq -r '.solution' <<<"$finding")" == "Run harden"* ]]
}

@test "the code tree of the earlier layout is reported and left to the user" {
  install_earlier_tree
  local before mode finding
  before="$(sudo find "$EARLIER_TREE" -printf '%p %u:%g %m\n' | sort)"
  for mode in audit harden; do
    if [ "$mode" = "harden" ]; then
      provision harden --profile minimal
    else
      provision audit
    fi
    [ "$(count_findings setup.earlier_tree_present)" -eq 1 ]
    finding="$(sudo jq -c '.findings[] | select(.id == "setup.earlier_tree_present")' "$RUN_JSON")"
    [ "$(jq -r '.severity + " " + .status + " " + .source' <<<"$finding")" = "medium unfixed setup" ]
    [[ "$(jq -r '.solution' <<<"$finding")" == *"remove it yourself"* ]]
    [[ "$(jq -r '.solution' <<<"$finding")" == *"Nothing of linux-setup starts from $EARLIER_TREE"* ]]
    # Only the tree is there: nothing about units.
    [ "$(count_findings setup.earlier_units_present)" -eq 0 ]
  done
  [ "$(sudo find "$EARLIER_TREE" -printf '%p %u:%g %m\n' | sort)" = "$before" ]
  sudo cmp "$FIXTURES/tree-marker" "$EARLIER_TREE/backend/marker"
}

@test "plan lists the removal of each earlier unit and launcher" {
  install_earlier_units
  run env LS_PLAN_OUT="$PLAN" bash "$REPO_ROOT/scripts/provision-security.sh" plan --profile minimal
  [ "$status" -eq 0 ]
  local f
  for f in "${EARLIER_FILES[@]}"; do
    [ "$(jq -r --arg f "$f" '[.actions[] | select(.target == $f) | .type + " " + .action] | join(",")' "$PLAN")" = "file remove" ]
  done
  # Every action keeps the plan's shape: type, target and action, a detail
  # when there is one, and the optional note that says what an action
  # means for the user.
  jq -e 'all(.actions[]; (keys - ["action", "detail", "note", "target", "type"]) == [] and has("type") and has("target") and has("action"))' "$PLAN"
  # A removal has the four keys and no note.
  jq -e 'all(.actions[] | select(.type == "file"); keys == ["action", "detail", "target", "type"])' "$PLAN"
  # The plan changed nothing.
  for f in "${EARLIER_FILES[@]}"; do
    sudo cmp "$FIXTURES/$(basename "$f")" "$f"
  done
}

@test "a harden without the earlier layout removes nothing and says nothing about it" {
  provision harden --profile minimal
  [ "$(earlier_disable_calls)" -eq 0 ]
  [[ "$RUN_OUTPUT" != *"earlier layout"* ]]
  [ "$(sudo jq '[.findings[] | select(.id | startswith("setup.earlier_"))] | length' "$RUN_JSON")" -eq 0 ]
}

@test "a second harden finds nothing left of the earlier layout" {
  install_earlier_units
  provision harden --profile minimal
  : > "$CALLS"
  provision harden --profile minimal
  [ "$(earlier_disable_calls)" -eq 0 ]
  [ "$(count_findings setup.earlier_units_present)" -eq 0 ]
  [[ "$RUN_OUTPUT" != *"earlier layout"* ]]
  local f
  for f in "${EARLIER_FILES[@]}"; do
    [ ! -e "$f" ]
    # The first run's backup is the only one.
    [ "$(sudo find "$BACKUPS" -maxdepth 1 -name "$(basename "$f")_*" | wc -l)" -eq 1 ]
  done
}
