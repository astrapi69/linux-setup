#!/usr/bin/env bats
# Tests for issue #67: automatic security updates (unattended-upgrades).
# TDD: written before the implementation. Harden tests run under sudo on
# the disposable CI runner with a stubbed PATH.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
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
}

teardown() {
  # Only the CI runner is disposable; a skipped test must not delete a real file.
  if [ -n "${GITHUB_ACTIONS:-}" ] && [[ -f /etc/apt/apt.conf.d/20auto-upgrades ]]; then
    sudo rm -f /etc/apt/apt.conf.d/20auto-upgrades
  fi
  rm -rf "$STUB"
}

@test "harden installs unattended-upgrades" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  grep "^apt install" "$CALLS" | grep -q "unattended-upgrades"
}

@test "harden enables periodic updates and unattended upgrade" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  [ -f /etc/apt/apt.conf.d/20auto-upgrades ]
  grep -q 'APT::Periodic::Update-Package-Lists "1"' /etc/apt/apt.conf.d/20auto-upgrades
  grep -q 'APT::Periodic::Unattended-Upgrade "1"' /etc/apt/apt.conf.d/20auto-upgrades
}

@test "verify-security-json emits findings when auto-upgrades are disabled" {
  printf '#!/usr/bin/env bash\necho "%s \\"0\\";" "$1"\n' > "$STUB/apt-config"
  chmod +x "$STUB/apt-config"
  OUT="$STUB/report.json"
  run env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
  run jq -r '[.findings[] | select(.source == "updates")] | length' "$OUT"
  [ "$output" -ge 2 ]
}

@test "verify-security-json emits no updates findings when enabled" {
  printf '#!/usr/bin/env bash\necho "%s \\"1\\";" "$1"\n' > "$STUB/apt-config"
  chmod +x "$STUB/apt-config"
  OUT="$STUB/report.json"
  run env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/verify-security-json.sh" --json-out "$OUT"
  [ "$status" -le 1 ]
  run jq -r '[.findings[] | select(.source == "updates")] | length' "$OUT"
  [ "$output" = "0" ]
}
