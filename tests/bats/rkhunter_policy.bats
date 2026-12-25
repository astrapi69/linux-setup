#!/usr/bin/env bats
# Tests for issue #143: rkhunter self-update is disabled by distro policy
# (WEB_CMD=/bin/false on Debian/Ubuntu); harden must detect and say so.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}

@test "harden checks WEB_CMD before running rkhunter --update" {
  run grep -c "WEB_CMD" "$REPO_ROOT/scripts/provision-security.sh"
  [ "$output" -ge 2 ]
  grep -q "/bin/false" "$REPO_ROOT/scripts/provision-security.sh"
}

@test "FAQ documents the rkhunter distro update policy" {
  grep -q "WEB_CMD=/bin/false" "$REPO_ROOT/docs/wiki/FAQ-&-Troubleshooting.md"
}
