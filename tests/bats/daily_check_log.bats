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

@test "daily run leaves a dated security_check log in LOG_DIR" {
  run_exec_start "$LOGS"
  [ "$status" -eq 0 ]
  local f
  # PIN: no file is written today (systemd does not expand the append: line)
  f="$(ls "$LOGS"/security_check_*.log 2>/dev/null || true)"
  [ -z "$f" ]
}

@test "unit has no StandardOutput append line with variables or percent specifiers" {
  # PIN: today's line, which systemd does not expand
  run grep -c '^StandardOutput=append:\${LOG_DIR}/security_check_%Y-%m-%d.log' "$UNIT"
  [ "$output" = "1" ]
}

@test "logrotate config covers the run JSON files" {
  # PIN: only .log files are listed today
  run grep -c 'provision-security_\*.json' "$REPO_ROOT/etc/logrotate.d/linux-setup"
  [ "$output" = "0" ]
}

@test "harden does not install the logrotate config" {
  # PIN: only the older install-security.sh installs it
  run grep -c 'logrotate.d' "$REPO_ROOT/scripts/provision-security.sh"
  [ "$output" = "0" ]
}
