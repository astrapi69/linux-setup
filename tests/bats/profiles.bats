#!/usr/bin/env bats
# Tests for issues #71 (real profiles) and #73 (egress filtering per
# profile). TDD: written before the implementation. Harden tests run
# under sudo on the disposable CI runner with a stubbed PATH.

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
  # sshd -T prints a configuration that names no port: harden then allows
  # the OpenSSH profile and goes on with the UFW defaults. Without one the
  # ports are unknown and UFW is left as it is.
  printf '#!/usr/bin/env bash\necho "sshd $*" >> "%s"\nif [ "$1" = -T ]; then echo "permitrootlogin no"; fi\nexit 0\n' "$CALLS" > "$STUB/sshd"
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
}

teardown() {
  # Only the CI runner is disposable; a skipped test must not delete a real file.
  if [ -n "${GITHUB_ACTIONS:-}" ] && [[ -f /etc/default/linux-setup ]] && grep -q "LS_PROFILE" /etc/default/linux-setup; then
    sudo rm -f /etc/default/linux-setup
  fi
  rm -rf "$STUB"
}

run_harden() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden --profile "$1"
}

@test "profile definitions exist for desktop, server and minimal" {
  for p in desktop server minimal; do
    [ -f "$REPO_ROOT/security/profiles/$p.conf" ]
    grep -q "ENABLE_FALCO=" "$REPO_ROOT/security/profiles/$p.conf"
    grep -q "ENABLE_AIDE=" "$REPO_ROOT/security/profiles/$p.conf"
    grep -q "UFW_DEFAULT_OUTGOING=" "$REPO_ROOT/security/profiles/$p.conf"
  done
}

@test "minimal profile skips falco and aide" {
  run_harden minimal
  [ "$status" -eq 0 ]
  [ -s "$CALLS" ]
  run bash -c 'grep "^apt-get install" "$1" | grep -q "falco"' _ "$CALLS"
  [ "$status" -eq 1 ]
  ! grep "^apt-get install" "$CALLS" | grep -q "aide"
}

@test "desktop profile installs falco and aide" {
  run_harden desktop
  [ "$status" -eq 0 ]
  grep "^apt-get install" "$CALLS" | grep -q "falco"
  grep "^apt-get install" "$CALLS" | grep -q "aide"
}

@test "server profile denies outgoing by default with an allowlist" {
  run_harden server
  [ "$status" -eq 0 ]
  grep -q "^ufw default deny outgoing" "$CALLS"
  grep -q "^ufw allow out 53" "$CALLS"
  grep -q "^ufw allow out 443/tcp" "$CALLS"
  grep -q "^ufw allow out 123/udp" "$CALLS"
}

@test "desktop profile keeps allow outgoing" {
  run_harden desktop
  [ "$status" -eq 0 ]
  grep -q "^ufw default allow outgoing" "$CALLS"
  ! grep -q "^ufw default deny outgoing" "$CALLS"
}

@test "unknown profile is rejected" {
  run_harden does-not-exist
  # die() in provision-security.sh: exit 1 with the reason
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unknown profile: does-not-exist"* ]]
}

@test "profile is recorded in /etc/default/linux-setup" {
  run_harden server
  [ "$status" -eq 0 ]
  grep -q 'LS_PROFILE="server"' /etc/default/linux-setup
}
