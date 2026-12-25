#!/usr/bin/env bats
# Tests for issue #141: pipefail + grep -q SIGPIPE.
# `cmd | grep -q` under set -o pipefail fails when the writer gets
# SIGPIPE after grep exits at the first match (long unit lists etc.).
# Use process substitution: grep -q PATTERN < <(cmd).

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  # match single-pipe pipelines, not '|| grep -q' OR-lists
  UNSAFE_PIPE_RE='(^|[^|])\| grep -q'
}

@test "no pipefail-unsafe 'cmd | grep -q' pipelines in shell scripts" {
  # The scan below passes on an empty file list without looking at anything.
  run git -C "$REPO_ROOT" ls-files '*.sh'
  [ "$status" -eq 0 ]
  [ -n "$output" ]
  run bash -c "cd '$REPO_ROOT' && git ls-files -z '*.sh' | xargs -0 grep -lE '$UNSAFE_PIPE_RE' || true"
  [ -z "$output" ]
}

@test "the scan pattern flags 'cmd | grep -q' and not an OR-list or a process substitution" {
  local dir="$BATS_TEST_TMPDIR"
  printf 'systemctl list-units | grep -q foo\n' > "$dir/unsafe.sh"
  printf 'test -f x || grep -q foo y\ngrep -q foo < <(systemctl list-units)\n' > "$dir/safe.sh"
  run grep -lE "$UNSAFE_PIPE_RE" "$dir/unsafe.sh" "$dir/safe.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "$dir/unsafe.sh" ]
}

@test "install-falco resolves alias targets instead of enabling linked units" {
  grep -q "systemctl show" "$REPO_ROOT/scripts/install-falco.sh"
}
