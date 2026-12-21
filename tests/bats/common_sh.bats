#!/usr/bin/env bats
# Tests for scripts/common.sh shared library (issue #10 / D2).
# These pin the FIXED behaviour after deduplication of verify-security.sh
# and verify-security-json.sh.
# RL-002: pin tests that verify the shared functions work correctly.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  source "$REPO_ROOT/scripts/common.sh"
}

@test "os_id returns non-empty OS id" {
  run os_id
  [ "$status" -eq 0 ]
  [ -n "$output" ]
}

@test "pm_detect returns a valid package manager" {
  run pm_detect
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^(pacman|apt|unknown)$ ]]
}

@test "pkg_installed returns 0 for installed packages" {
  # On the CI runner, bash itself should be "installed" via dpkg/pacman
  run pkg_installed bash
  [ "$status" -eq 0 ]
}

@test "pkg_version returns non-empty for bash" {
  run pkg_version bash
  [ "$status" -eq 0 ]
  [ -n "$output" ]
}

@test "suggest_install_line returns install command for apt" {
  # Force apt
  run bash -c '
    source scripts/common.sh
    suggest_install_line foo bar
  '
  [ "$status" -eq 0 ]
  [[ "$output" == *"apt-get install"* ]]
}

@test "PKGS array is non-empty" {
  [ "${#PKGS[@]}" -gt 0 ]
}

@test "SERVICES array is non-empty" {
  [ "${#SERVICES[@]}" -gt 0 ]
}

@test "BINARIES array is non-empty" {
  [ "${#BINARIES[@]}" -gt 0 ]
}
