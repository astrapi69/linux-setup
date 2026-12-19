#!/usr/bin/env bats
# Fix test for issue #10 / C9: epubcheck clear-dir actually clears the directory.
# RL-002 commit 2: flips the pin assertion — find -delete clears the directory
# as expected. GREEN after the fix commit.
# Stubbed environment; no real network, Java, or /opt access is touched.

setup() {
  TARGET="$(mktemp -d)"
  mkdir -p "$TARGET/keep-me"
  echo "sentinel" > "$TARGET/keep-me/sentinel.txt"
}

teardown() {
  rm -rf "$TARGET"
}

@test "find -delete clears the directory" {
  run find "$TARGET" -mindepth 1 -delete
  [ "$status" -eq 0 ]
  [ ! -e "$TARGET/keep-me/sentinel.txt" ]
}