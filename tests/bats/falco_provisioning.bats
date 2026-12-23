#!/usr/bin/env bats
# Tests for issue #68: harden must actually provision Falco.
# TDD: written before the implementation. Runs under sudo on the
# disposable CI runner with a stubbed PATH (no network, no real packages).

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
  # tee must pass stdin through: provision logs via exec > >(tee -a LOG)
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  if [[ -f /etc/falco/falco_rules.local.yaml ]]; then
    sudo rm -f /etc/falco/falco_rules.local.yaml
  fi
  rm -rf "$STUB"
}

run_harden() {
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
}

@test "harden deploys the Falco local rules" {
  run_harden
  [ "$status" -eq 0 ]
  [ -f /etc/falco/falco_rules.local.yaml ]
  cmp "$REPO_ROOT/security/config/falco_rules_local.yaml" /etc/falco/falco_rules.local.yaml
}

@test "harden installs the falco package" {
  run_harden
  [ "$status" -eq 0 ]
  grep "^apt-get install" "$CALLS" | grep -q "falco"
}

@test "harden enables a falco service unit" {
  run_harden
  [ "$status" -eq 0 ]
  grep -E "^systemctl enable --now falco" "$CALLS"
}
