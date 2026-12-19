#!/usr/bin/env bats
# Pin test for issue #10 / C9: epubcheck clear-dir is a no-op due to quoted glob.
# RL-002 commit 1: pins today's (defective) behaviour — green on today's code.
# The fix commit flips the assertion to prove the directory is actually cleared.
# Stubbed environment; no real network, Java, or /opt access is touched.

setup() {
  TARGET="$(mktemp -d)"
  mkdir -p "$TARGET/keep-me"
  echo "sentinel" > "$TARGET/keep-me/sentinel.txt"
}

teardown() {
  rm -rf "$TARGET"
}

@test "pin: quoted glob rm -rf does not clear the directory (defect)" {
  # Reproduces install-epubcheck.sh:46: sudo rm -rf "${INSTALL_DIR:?}/*"
  # With the glob inside quotes it is not expanded; nothing is deleted.
  run rm -rf "${TARGET:?}/*"
  [ "$status" -eq 0 ]
  [ -f "$TARGET/keep-me/sentinel.txt" ]
}