#!/usr/bin/env bats
# The fix action end to end: the CLI, started with sudo as its help text
# says, calls the backend, which runs the real provision-security.sh.
# Runs as root on the disposable CI runner with a stubbed PATH; skipped
# everywhere else, because it writes below /var/log and /var/lib.
#
# RL-002 commit 1: the tests pin today's behaviour; the fix turns the
# assertions marked PIN.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STATE="/var/lib/linux-setup/state/latest.json"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sshd sysctl curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  sudo rm -f "$STATE"
}

teardown() {
  [ -n "${STUB:-}" ] && rm -rf "$STUB"
  return 0
}

cli_fix() {
  run sudo env PATH="$STUB:$PATH" python3 "$REPO_ROOT/backend/linux_setup_cli.py" fix "$1" --yes
}

@test "the CLI fix action as root reaches the fix handler of the script" {
  cli_fix lynis.KRNL-5830
  # PIN: the backend stops with a NameError before it starts the script.
  [ "$status" -ne 0 ]
  [[ "$output" == *"NameError"* ]]
  [ ! -f "$STATE" ]
}

@test "the CLI fix action fails for a fix id the script does not know" {
  cli_fix no.such.fix
  # PIN: fails, but for the NameError above and not for the unknown id.
  [ "$status" -ne 0 ]
  [[ "$output" == *"NameError"* ]]
  [ ! -f "$STATE" ]
}
