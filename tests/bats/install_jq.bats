#!/usr/bin/env bats
# Functional tests for scripts/install-jq.sh (issue #3).
# The script was truncated mid-case and could not parse. Test 1 pins the
# already-installed early-exit path; test 2 forces the install path with a
# stubbed package manager, which reaches the truncated case and fails on
# the unrepaired script.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}

@test "install-jq.sh exits 0 when jq is already installed" {
  # Without the stubs the script installs jq through sudo apt when it is missing.
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "may install a package as root, only on the CI runner"
  cd "$REPO_ROOT/scripts"
  run bash ./install-jq.sh
  [ "$status" -eq 0 ]
}

@test "install-jq.sh completes the install path (stubbed package manager)" {
  STUB="$(mktemp -d)"
  # dpkg: jq counts as installed once the stub apt-get "installed" it
  printf '#!/usr/bin/env bash\n[ -f "%s/installed" ] && exit 0\nexit 1\n' "$STUB" > "$STUB/dpkg"
  # apt-get: log calls, mark jq installed on install
  printf '#!/usr/bin/env bash\necho "apt-get $*" >> "%s/calls.log"\nif [ "${1:-}" = "install" ]; then touch "%s/installed"; fi\nexit 0\n' "$STUB" "$STUB" > "$STUB/apt-get"
  # sudo: already root in the test, just exec so PATH stubs stay in effect
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/dpkg" "$STUB/apt-get" "$STUB/sudo"
  cd "$REPO_ROOT/scripts"
  run env PATH="$STUB:$PATH" bash ./install-jq.sh
  rm -rf "$STUB"
  [ "$status" -eq 0 ]
}

@test "install-jq.sh started outside scripts/ stops: it looks for init_scripts.sh in the working directory" {
  # Pins today's behaviour: the wiki's one-off installers start it from the
  # checkout's root (bash scripts/install-jq.sh), and it stops there. The
  # fix turns these assertions. Stubs as in the case above.
  STUB="$(mktemp -d)"
  printf '#!/usr/bin/env bash\n[ -f "%s/installed" ] && exit 0\nexit 1\n' "$STUB" > "$STUB/dpkg"
  printf '#!/usr/bin/env bash\necho "apt-get $*" >> "%s/calls.log"\nif [ "${1:-}" = "install" ]; then touch "%s/installed"; fi\nexit 0\n' "$STUB" "$STUB" > "$STUB/apt-get"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/dpkg" "$STUB/apt-get" "$STUB/sudo"
  local dir
  for dir in "$REPO_ROOT" "$STUB"; do
    rm -f "$STUB/installed" "$STUB/calls.log"
    cd "$dir"
    run env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/install-jq.sh"
    echo "working directory: $dir"
    printf '%s\n' "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"init_scripts.sh not found in current directory"* ]]
    [ ! -e "$STUB/calls.log" ]
  done
  cd "$REPO_ROOT"
  rm -rf "$STUB"
}