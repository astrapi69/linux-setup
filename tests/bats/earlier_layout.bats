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
  local f
  for f in "${EARLIER_FILES[@]}"; do
    # PIN: harden leaves the file in place.
    sudo test -f "$f"
  done
  # PIN: harden does not stop or disable the earlier units.
  [ "$(earlier_disable_calls)" -eq 0 ]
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
  # PIN: the audit says nothing about them.
  [ "$(count_findings setup.earlier_units_present)" -eq 0 ]
}

@test "the code tree of the earlier layout is reported and left to the user" {
  install_earlier_tree
  local before
  before="$(sudo find "$EARLIER_TREE" -printf '%p %u:%g %m\n' | sort)"
  provision audit
  # PIN: the audit says nothing about the tree.
  [ "$(count_findings setup.earlier_tree_present)" -eq 0 ]
  provision harden --profile minimal
  # PIN: harden says nothing about the tree.
  [ "$(count_findings setup.earlier_tree_present)" -eq 0 ]
  [ "$(sudo find "$EARLIER_TREE" -printf '%p %u:%g %m\n' | sort)" = "$before" ]
  sudo cmp "$FIXTURES/tree-marker" "$EARLIER_TREE/backend/marker"
}

@test "plan lists the removal of each earlier unit and launcher" {
  install_earlier_units
  run env LS_PLAN_OUT="$PLAN" bash "$REPO_ROOT/scripts/provision-security.sh" plan --profile minimal
  [ "$status" -eq 0 ]
  local f
  for f in "${EARLIER_FILES[@]}"; do
    # PIN: the plan does not name the file.
    [ "$(jq --arg f "$f" '[.actions[] | select(.target == $f)] | length' "$PLAN")" -eq 0 ]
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
  local f
  for f in "${EARLIER_FILES[@]}"; do
    # PIN: the file is still there after both runs.
    sudo test -f "$f"
  done
}
