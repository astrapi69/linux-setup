#!/usr/bin/env bats
# The daily security check must leave a dated log file in LOG_DIR, which the
# TUI report viewer, install-security-timer.sh and logrotate all wait for.
# The unit's ExecStart line is run for real here (with systemd's own
# substitution rules applied and the verify script replaced by a stub), so
# the test measures what the service would write, not what the file says.
# systemd.service(5): "$$" is a literal dollar sign in a command line;
# systemd.unit(5): "%%" is a literal percent sign.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  UNIT="$REPO_ROOT/security/systemd/security-check.service"
  WORK="$(mktemp -d)"
  LOGS="$WORK/logs"
  mkdir -p "$LOGS"
  printf '#!/usr/bin/env bash\necho "stub report line"\necho "stub error line" >&2\n' > "$WORK/verify-security.sh"
  chmod +x "$WORK/verify-security.sh"
}

teardown() {
  rm -rf "$WORK"
}

# Run the unit's ExecStart as systemd would: LOG_DIR comes from the
# environment (EnvironmentFile), "$$" and "%%" are unescaped, and the
# installed script path is replaced by the stub.
run_exec_start() {
  local cmd
  cmd="$(grep '^ExecStart=' "$UNIT")"
  cmd="${cmd#ExecStart=}"
  cmd="${cmd//\$\$/__DOLLAR__}"
  cmd="${cmd//%%/%}"
  cmd="${cmd//__DOLLAR__/\$}"
  cmd="${cmd//\/usr\/local\/lib\/linux-setup\/scripts\/verify-security.sh/$WORK/verify-security.sh}"
  # the command line goes through a file so no shell layer re-parses it
  printf '%s\n' "$cmd" > "$WORK/exec-start.sh"
  if [ -n "${1:-}" ]; then
    run env LOG_DIR="$1" bash "$WORK/exec-start.sh"
  else
    run env -u LOG_DIR bash "$WORK/exec-start.sh"
  fi
}

@test "daily run leaves a dated security_check log in LOG_DIR with stdout and stderr" {
  run_exec_start "$LOGS"
  [ "$status" -eq 0 ]
  [ -f "$LOGS/security_check_$(date +%F).log" ]
  run cat "$LOGS/security_check_$(date +%F).log"
  [[ "$output" == *"stub report line"* ]]
  [[ "$output" == *"stub error line"* ]]
}

@test "a second run the same day appends to the same file" {
  run_exec_start "$LOGS"
  run_exec_start "$LOGS"
  run grep -c "stub report line" "$LOGS/security_check_$(date +%F).log"
  [ "$output" = "2" ]
}

@test "the exit status of the verify script is passed on and its output still logged" {
  printf '#!/usr/bin/env bash\necho partial\nexit 3\n' > "$WORK/verify-security.sh"
  run_exec_start "$LOGS"
  [ "$status" -eq 3 ]
  run grep -c partial "$LOGS/security_check_$(date +%F).log"
  [ "$output" = "1" ]
}

@test "no output goes anywhere but the log file" {
  run_exec_start "$LOGS"
  [ -z "$output" ]
}

@test "unit does not use append: with variables or percent specifiers" {
  run grep -E '^Standard(Output|Error)=append:' "$UNIT"
  [ "$status" -ne 0 ]
}

@test "unit keeps its ordering, user and environment file" {
  grep -q '^EnvironmentFile=/etc/default/linux-setup' "$UNIT"
  grep -q '^User=root' "$UNIT"
  grep -q '^Type=oneshot' "$UNIT"
}

@test "systemd-analyze reports nothing about ExecStart or Standard output lines" {
  command -v systemd-analyze >/dev/null 2>&1 || skip "systemd-analyze not on this runner"
  cp "$UNIT" "$WORK/security-check.service"
  run systemd-analyze verify --man=no "$WORK/security-check.service"
  [ "$status" -eq 0 ]
  [[ "$output" != *"ExecStart"* ]]
  [[ "$output" != *"StandardOutput"* ]]
  [[ "$output" != *"StandardError"* ]]
}

@test "systemd-analyze names ExecStart and the Standard output lines when they are broken" {
  command -v systemd-analyze >/dev/null 2>&1 || skip "systemd-analyze not on this runner"
  # The control for the case above: the unit without a command and with
  # relative append: paths, which systemd rejects (systemd v259:
  # "Service has no ExecStart=, ExecStop=, or SuccessAction=. Refusing."
  # in src/core/service.c, "StandardOutput= path is not absolute" from
  # path_simplify_and_warn in src/shared/parse-helpers.c).
  grep -v '^ExecStart=' "$UNIT" > "$WORK/security-check.service"
  printf 'ExecStart=\nStandardOutput=append:relative.log\nStandardError=append:relative.log\n' \
    >> "$WORK/security-check.service"
  run systemd-analyze verify --man=no "$WORK/security-check.service"
  [ "$status" -ne 0 ]
  [[ "$output" == *"ExecStart"* ]]
  [[ "$output" == *"StandardOutput"* ]]
  [[ "$output" == *"StandardError"* ]]
}

@test "logrotate config covers the daily log and the per-run log and JSON files" {
  local conf="$REPO_ROOT/etc/logrotate.d/linux-setup"
  grep -q '/var/log/linux-setup/security_check_\*.log' "$conf"
  grep -q '/var/log/linux-setup/provision-security_\*.log' "$conf"
  grep -q '/var/log/linux-setup/provision-security_\*.json' "$conf"
}

@test "logrotate config parses (logrotate -d)" {
  command -v logrotate >/dev/null 2>&1 || skip "logrotate not on this runner"
  cp "$REPO_ROOT/etc/logrotate.d/linux-setup" "$WORK/conf"
  chmod 0644 "$WORK/conf"
  run logrotate -d -s "$WORK/state" "$WORK/conf"
  [ "$status" -eq 0 ]
}

@test "harden installs the logrotate config" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  local stub="$WORK/stub" cmd
  mkdir -p "$stub"
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sed sshd curl gpg; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$stub/$cmd"
    chmod +x "$stub/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$stub/sudo"
  chmod +x "$stub/sudo"
  sudo rm -f /etc/logrotate.d/linux-setup
  run sudo env PATH="$stub:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  sudo rm -rf /usr/local/lib/linux-setup
  [ -f /etc/logrotate.d/linux-setup ]
  run cmp /etc/logrotate.d/linux-setup "$REPO_ROOT/etc/logrotate.d/linux-setup"
  sudo rm -f /etc/logrotate.d/linux-setup
  [ "$status" -eq 0 ]
}
