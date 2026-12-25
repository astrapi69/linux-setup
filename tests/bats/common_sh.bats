#!/usr/bin/env bats
# Tests for scripts/common.sh shared library (issue #10 / D2).
# These pin the FIXED behaviour after deduplication of verify-security.sh
# and verify-security-json.sh.
# RL-002: pin tests that verify the shared functions work correctly.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  source "$REPO_ROOT/scripts/common.sh"
}

teardown() {
  # The root cases leave files owned by root, which the normal user cannot
  # remove with the temp directory.
  [ -z "${ROOT_DIR:-}" ] || sudo rm -rf "$ROOT_DIR"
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

# --- apt_lists_fresh (issue #151): the rule harden and the AIDE installer
# follow before apt-get update. common.sh reads the seams when it is
# sourced, so each case sources it in a shell of its own.

lists_fresh() {
  run env LS_APT_UPDATE_STAMP="$BATS_TEST_TMPDIR/stamp" LS_APT_LISTS_DIR="$BATS_TEST_TMPDIR/lists" \
    LS_APT_LISTS_MAX_AGE="${LIMIT:-}" \
    bash -c 'source "$1" && apt_lists_fresh' _ "$REPO_ROOT/scripts/common.sh"
}

@test "apt_lists_fresh: an update stamp one hour old is fresh against the default limit" {
  touch -d '1 hour ago' "$BATS_TEST_TMPDIR/stamp"
  lists_fresh
  [ "$status" -eq 0 ]
  [[ "$output" == *"apt update skipped: the package lists are 60 minutes old, the limit is 6 hours"* ]]
}

@test "apt_lists_fresh: an update stamp seven hours old is not fresh" {
  touch -d '7 hours ago' "$BATS_TEST_TMPDIR/stamp"
  lists_fresh
  [ "$status" -eq 1 ]
  [[ "$output" == *"apt update runs: the package lists are 420 minutes old, the limit is 6 hours"* ]]
}

@test "apt_lists_fresh: without a stamp, apt's lock file is no list" {
  mkdir -p "$BATS_TEST_TMPDIR/lists"
  touch "$BATS_TEST_TMPDIR/lists/lock"
  lists_fresh
  [ "$status" -eq 1 ]
  [[ "$output" == *"apt update runs: no package lists found"* ]]
}

@test "apt_lists_fresh: without a stamp, the newest list gives the age" {
  mkdir -p "$BATS_TEST_TMPDIR/lists"
  touch -d '10 days ago' "$BATS_TEST_TMPDIR/lists/deb.example.org_dists_oldstable_InRelease"
  touch -d '1 hour ago' "$BATS_TEST_TMPDIR/lists/deb.example.org_dists_stable_InRelease"
  lists_fresh
  [ "$status" -eq 0 ]
  [[ "$output" == *"deb.example.org_dists_stable_InRelease"* ]]
}

@test "apt_lists_fresh: a limit that is not a number of seconds lets apt update run" {
  touch -d '1 hour ago' "$BATS_TEST_TMPDIR/stamp"
  LIMIT=soon lists_fresh
  [ "$status" -eq 1 ]
  [[ "$output" == *"apt update runs: LS_APT_LISTS_MAX_AGE must be a number of seconds, not: soon"* ]]
}

# --- root_file_differs, install_root_file, install_root_dir (issue #151):
# what is already in place, with its content, owner and mode, is not
# written again.

@test "root_file_differs: a destination that does not exist differs" {
  printf 'content\n' > "$BATS_TEST_TMPDIR/src"
  run root_file_differs 0644 "$BATS_TEST_TMPDIR/src" "$BATS_TEST_TMPDIR/missing"
  [ "$status" -eq 0 ]
}

@test "root_file_differs: a destination with the content but another owner differs" {
  [ "$(id -u)" -ne 0 ] || skip "the files of root are owned by root"
  printf 'content\n' > "$BATS_TEST_TMPDIR/src"
  cp "$BATS_TEST_TMPDIR/src" "$BATS_TEST_TMPDIR/dst"
  chmod 0644 "$BATS_TEST_TMPDIR/dst"
  run root_file_differs 0644 "$BATS_TEST_TMPDIR/src" "$BATS_TEST_TMPDIR/dst"
  [ "$status" -eq 0 ]
}

@test "root_file_differs: a link to an equal file differs" {
  printf 'content\n' > "$BATS_TEST_TMPDIR/src"
  ln -s "$BATS_TEST_TMPDIR/src" "$BATS_TEST_TMPDIR/link"
  run root_file_differs 0644 "$BATS_TEST_TMPDIR/src" "$BATS_TEST_TMPDIR/link"
  [ "$status" -eq 0 ]
}

# The root cases write files owned by root, in the test's temp directory.
root_case() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  ROOT_DIR="$BATS_TEST_TMPDIR/root"
  sudo install -d -m 0755 -o root -g root "$ROOT_DIR"
  printf 'content\n' > "$BATS_TEST_TMPDIR/src"
}

# Inode, mode, owner, modification and status change time of <path>.
full_stamp() {
  sudo stat -c '%i %a %u %g %y %z' "$1"
}

in_root_shell() {
  sudo bash -c 'source "$1" && shift && "$@"' _ "$REPO_ROOT/scripts/common.sh" "$@"
}

@test "install_root_file leaves a file with the content, owner and mode untouched" {
  root_case
  sudo install -m 0644 -o root -g root "$BATS_TEST_TMPDIR/src" "$ROOT_DIR/file"
  local before
  before="$(full_stamp "$ROOT_DIR/file")"
  sleep 1
  in_root_shell install_root_file 0644 "$BATS_TEST_TMPDIR/src" "$ROOT_DIR/file"
  [ "$(full_stamp "$ROOT_DIR/file")" = "$before" ]
  # The same as a normal user, who calls sudo for the install.
  install_root_file 0644 "$BATS_TEST_TMPDIR/src" "$ROOT_DIR/file"
  [ "$(full_stamp "$ROOT_DIR/file")" = "$before" ]
}

@test "install_root_file installs a file whose content or mode differs" {
  root_case
  install_root_file 0755 "$BATS_TEST_TMPDIR/src" "$ROOT_DIR/sub/file"
  [ "$(sudo stat -c '%a %u %g' "$ROOT_DIR/sub/file")" = "755 0 0" ]
  sudo chmod 0700 "$ROOT_DIR/sub/file"
  in_root_shell install_root_file 0755 "$BATS_TEST_TMPDIR/src" "$ROOT_DIR/sub/file"
  [ "$(sudo stat -c '%a %u %g' "$ROOT_DIR/sub/file")" = "755 0 0" ]
  printf 'changed\n' > "$BATS_TEST_TMPDIR/src"
  in_root_shell install_root_file 0755 "$BATS_TEST_TMPDIR/src" "$ROOT_DIR/sub/file"
  sudo cmp "$BATS_TEST_TMPDIR/src" "$ROOT_DIR/sub/file"
}

@test "install_root_dir leaves a directory with owner and mode untouched and sets them otherwise" {
  root_case
  local before
  before="$(full_stamp "$ROOT_DIR")"
  sleep 1
  in_root_shell install_root_dir 0755 "$ROOT_DIR"
  [ "$(full_stamp "$ROOT_DIR")" = "$before" ]
  sudo chmod 0700 "$ROOT_DIR"
  in_root_shell install_root_dir 0755 "$ROOT_DIR"
  [ "$(sudo stat -c '%a %u %g' "$ROOT_DIR")" = "755 0 0" ]
  install_root_dir 0750 "$ROOT_DIR/new"
  [ "$(sudo stat -c '%a %u %g' "$ROOT_DIR/new")" = "750 0 0" ]
}

# --- aide_watched_trees and the AIDE lock (issue #151): what harden
# searches for changes of its own run before it renews the AIDE baseline.

@test "aide_watched_trees names the trees of every regular rule of the tuned aide.conf, and no excluded tree lies below one" {
  local conf="$REPO_ROOT/security/config/aide.conf" expected tree excluded
  # Read here on its own: the paths of the lines that start with "/", those
  # that exist, in their order.
  expected="$(awk '/^\// { print $1 }' "$conf" | while IFS= read -r tree; do
    if [ -e "$tree" ] || [ -L "$tree" ]; then echo "$tree"; fi
  done)"
  [ -n "$expected" ]
  [ "$(aide_watched_trees "$conf")" = "$expected" ]
  # The search for changes reads every watched tree whole: an excluded tree
  # below one of them would make it see changes AIDE does not.
  while IFS= read -r excluded; do
    while IFS= read -r tree; do
      echo "excluded $excluded, watched $tree"
      [[ "$excluded" != "$tree" && "$excluded" != "$tree"/* ]]
    done <<< "$expected"
  done < <(awk '/^[!-]\// { sub(/^[!-]/, "", $1); print $1 }' "$conf")
}

@test "aide_watched_trees takes an equals rule, cuts a regular expression at the directory before it and leaves out what does not exist" {
  local dir="$BATS_TEST_TMPDIR/root"
  mkdir -p "$dir/plain" "$dir/regex/sub" "$dir/equals"
  {
    printf '# a comment\n'
    printf '@@define X y\n'
    printf '%s/plain Normal\n' "$dir"
    printf '%s/regex/sub/(a|b)? Normal\n' "$dir"
    printf '=%s/equals/ Normal\n' "$dir"
    printf '%s/missing Normal\n' "$dir"
    printf '!%s/plain/cache\n' "$dir"
    printf '%s/plain Normal\n' "$dir"
  } > "$BATS_TEST_TMPDIR/aide.conf"
  run aide_watched_trees "$BATS_TEST_TMPDIR/aide.conf"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' "$dir/plain" "$dir/regex/sub" "$dir/equals")" ]
}

@test "check-aide.sh and install-aide.sh use the same AIDE lock" {
  [ "$AIDE_LOCK" = "/run/linux-setup-aide.lock" ] || [ -n "${LS_AIDE_LOCK:-}" ]
  grep -qF 'AIDE_LOCK="${LS_AIDE_LOCK:-/run/linux-setup-aide.lock}"' "$REPO_ROOT/scripts/check-aide.sh"
  grep -qF 'AIDE_LOCK="${LS_AIDE_LOCK:-/run/linux-setup-aide.lock}"' "$REPO_ROOT/scripts/common.sh"
}
