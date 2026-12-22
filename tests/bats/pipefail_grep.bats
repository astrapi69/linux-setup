#!/usr/bin/env bats
# Tests for issue #141: pipefail + grep -q SIGPIPE.
# `cmd | grep -q` under set -o pipefail fails when the writer gets
# SIGPIPE after grep exits at the first match (long unit lists etc.).
# Use process substitution: grep -q PATTERN < <(cmd).

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}

@test "no pipefail-unsafe 'cmd | grep -q' pipelines in shell scripts" {
  # match single-pipe pipelines, not '|| grep -q' OR-lists
  run bash -c "cd '$REPO_ROOT' && git ls-files -z '*.sh' | xargs -0 grep -lE '(^|[^|])\| grep -q' || true"
  [ -z "$output" ]
}

@test "install-falco resolves alias targets instead of enabling linked units" {
  grep -q "systemctl show" "$REPO_ROOT/scripts/install-falco.sh"
}
