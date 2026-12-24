#!/usr/bin/env bats
# Tests for issues #124 (hard dependencies on fresh systems) and
# #125 (installed tree must be self-contained, incl. gui/).
# TDD: written before the implementation.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sshd sysctl curl gpg python3; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
}

teardown() {
  # Only the CI runner is disposable; a skipped test must not delete real files.
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    sudo rm -rf /usr/local/lib/linux-setup/gui
    # Restore the invariant other tests rely on: harden here re-installs
    # the Falco rules that falco_provisioning's teardown removed.
    if [[ -f /etc/falco/falco_rules.local.yaml ]]; then
      sudo rm -f /etc/falco/falco_rules.local.yaml
    fi
  fi
  rm -rf "$STUB"
}

@test "install_apt includes the toolkit's own hard dependencies" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  # harden with the stand-in apt: each package must be a whole argument of
  # the "apt install -y" call it made, not a piece of any line of the source.
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  grep -q "^apt install -y " "$CALLS"
  local pkg
  for pkg in jq python3-venv curl gnupg; do
    grep -qE "^apt install -y( [^ ]+)* ${pkg}( |\$)" "$CALLS"
  done
}

@test "preflight ensures jq before the first JSON write" {
  # jq must be checked/installed before json_set run_id
  local preflight_line json_line
  preflight_line="$(grep -n "command -v jq" "$REPO_ROOT/scripts/provision-security.sh" | head -1 | cut -d: -f1)"
  json_line="$(grep -n 'json_set "run_id"' "$REPO_ROOT/scripts/provision-security.sh" | head -1 | cut -d: -f1)"
  [ -n "$preflight_line" ]
  [ "$preflight_line" -lt "$json_line" ]
}

@test "audit without jq fails fast with a clear message" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  # Build a PATH that mirrors /usr/bin + /bin but without jq.
  mkdir -p "$STUB/nojq-bin"
  local f
  for f in /usr/bin/* /bin/*; do
    [ "$(basename "$f")" = "jq" ] || ln -s "$f" "$STUB/nojq-bin/" 2>/dev/null || true
  done
  run sudo env PATH="$STUB:$STUB/nojq-bin" bash "$REPO_ROOT/scripts/provision-security.sh" audit
  # die() in provision-security.sh: exit 1 with the reason
  [ "$status" -eq 1 ]
  [[ "$output" == *"jq is required but not installed"* ]]
}

@test "harden deploys gui/ root-owned into the install tree" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
  [ "$status" -eq 0 ]
  [ -f /usr/local/lib/linux-setup/gui/consent.py ]
  [ "$(stat -c '%U' /usr/local/lib/linux-setup/gui/consent.py)" = "root" ]
}

@test "CLI plan runs from a simulated install tree (self-contained)" {
  local sim="$STUB/install"
  mkdir -p "$sim"
  cp -a "$REPO_ROOT/scripts" "$REPO_ROOT/security" "$REPO_ROOT/backend" "$REPO_ROOT/gui" "$sim/"
  run python3 "$sim/backend/linux_setup_cli.py" plan --json
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.mode == "plan" and (.actions | type == "array")'
}
