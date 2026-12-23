#!/usr/bin/env bats
# Where the report of a run goes and who writes it. The copy in the home of
# the invoking user is that user's own file (issue #130). Without an
# invoking user the report goes to root's home, written by root.
# Runs under sudo on the disposable CI runner with a stubbed PATH, like
# report_ownership.bats; the invoking user is the runner's own user. HOME
# is /root as the daemon sets it for its caller. Skipped everywhere else,
# because it writes below /var/log, /root and the runner user's home.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sshd sysctl curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  ME="$(id -un)"
  USER_HOME="$(getent passwd "$ME" | cut -d: -f6)"
  [ -n "$USER_HOME" ]
  REPORT_DIR="$USER_HOME/linux-setup-report"
  # Root-owned files and directories that a run must leave as they are.
  MARKS="$(mktemp -d)"
  sudo rm -rf "$REPORT_DIR"
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  # rm does not follow a link: a link at REPORT_DIR goes, not its target.
  sudo rm -rf "$REPORT_DIR" "$MARKS" "$STUB"
}

# audit [env arguments] - an audit as root through sudo, HOME=/root (or
# AUDIT_HOME when a test sets it), and the path of that run's JSON in
# RUN_JSON, taken from the run's own output.
audit() {
  run sudo env "$@" HOME="${AUDIT_HOME:-/root}" PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" audit
  echo "$output" | tail -n 15
  [ "$status" -eq 0 ]
  [[ "$output" == *"Done. Logs under:"* ]]
  RUN_JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$RUN_JSON" ]
}

copy_failed_findings() {
  sudo jq '[.findings[] | select(.id == "report.copy_failed")] | length' "$RUN_JSON"
}

@test "the report and its directory are the invoking user's and hold the run's report" {
  audit
  [ "$(stat -c '%U' "$REPORT_DIR")" = "$ME" ]
  [ "$(stat -c '%U' "$REPORT_DIR/latest.md")" = "$ME" ]
  [ -r "$REPORT_DIR/latest.md" ]
  grep -qx '# Linux-Setup Security Report' "$REPORT_DIR/latest.md"
  [ "$(copy_failed_findings)" -eq 0 ]
}

@test "a link at latest.md leaves the file it points to as it was" {
  printf 'marker\n' > "$MARKS/marker.src"
  sudo install -m 0644 -o root -g root "$MARKS/marker.src" "$MARKS/marker"
  mkdir -p "$REPORT_DIR"
  ln -s "$MARKS/marker" "$REPORT_DIR/latest.md"
  audit
  # PIN
  grep -qx '# Linux-Setup Security Report' "$MARKS/marker"
  # PIN
  [ "$(stat -c '%U %a' "$MARKS/marker")" = "$ME 644" ]
}

@test "a link in place of the report directory leaves the directory it points to as it was" {
  sudo install -d -m 0755 -o root -g root "$MARKS/rootdir"
  ln -s "$MARKS/rootdir" "$REPORT_DIR"
  audit
  [ "$(stat -c '%U:%G %a' "$MARKS/rootdir")" = "root:root 755" ]
  # PIN
  sudo test -f "$MARKS/rootdir/latest.md"
  # PIN
  [ "$(copy_failed_findings)" -eq 0 ]
}

@test "without an invoking user the report goes to root's home, written by root" {
  local env_args
  for env_args in "-u SUDO_USER" "SUDO_USER=root"; do
    echo "case: env $env_args"
    sudo rm -f /root/linux-setup-report/latest.md
    # shellcheck disable=SC2086 # the case is one or two env arguments
    audit $env_args
    [ "$(sudo stat -c '%U' /root/linux-setup-report/latest.md)" = "root" ]
    sudo grep -qx '# Linux-Setup Security Report' /root/linux-setup-report/latest.md
    [ ! -e "$REPORT_DIR/latest.md" ]
    [ "$(copy_failed_findings)" -eq 0 ]
  done
}

@test "a SUDO_USER that names no account counts as no invoking user" {
  sudo rm -f /root/linux-setup-report/latest.md
  run sudo env SUDO_USER=no-such-user-linux-setup-test HOME=/root PATH="$STUB:$PATH" \
    bash "$REPO_ROOT/scripts/provision-security.sh" audit
  echo "$output" | tail -n 15
  # PIN: the run ends where it looks the account up, before its first line.
  [ "$status" -ne 0 ]
  # PIN
  [[ "$output" != *"Done. Logs under:"* ]]
  # PIN
  run sudo test -e /root/linux-setup-report/latest.md
  [ "$status" -ne 0 ]
}

@test "without an invoking user root writes no copy below a home it does not own" {
  # A HOME kept from another account: a directory of the runner's user.
  local home="$MARKS/home"
  mkdir "$home"
  AUDIT_HOME="$home"
  audit -u SUDO_USER
  # PIN
  [ "$(sudo stat -c '%U' "$home/linux-setup-report")" = "root" ]
  # PIN
  sudo grep -qx '# Linux-Setup Security Report' "$home/linux-setup-report/latest.md"
  # PIN
  [ "$(copy_failed_findings)" -eq 0 ]
}
