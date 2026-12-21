#!/usr/bin/env bats
# Smoke tests for the shell library. They pin today's behavior on the
# Ubuntu CI runner; defect-specific tests live with their fix PRs.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}

@test "every tracked shell script passes bash -n" {
  while IFS= read -r s; do
    bash -n "$REPO_ROOT/$s"
  done < <(git -C "$REPO_ROOT" ls-files '*.sh')
}

@test "common.sh pm() detects apt on the Ubuntu runner" {
  source "$REPO_ROOT/scripts/common.sh"
  [ "$(pm)" = "apt" ]
}

@test "detect_os.sh prints a non-empty OS id" {
  run bash "$REPO_ROOT/scripts/detect_os.sh"
  [ "$status" -eq 0 ]
  [ -n "$output" ]
}