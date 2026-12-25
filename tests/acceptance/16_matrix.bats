#!/usr/bin/env bats
# AC-4.9, Phase 4 exit criterion "the capability matrix in
# docs/wiki/CLI-&-Script-Reference.md has no gaps": every command of its CLI
# column exists in the installed CLI (linux-setup --help and each
# subcommand's --help; a cell "via `script`" names a script, which must
# exist), and the cells that say an interface offers none are counted. The
# count is reported, not judged: whether a gap is acceptable is the
# maintainer's decision. The matrix is read from the page at run time.

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  # The limit of each case in seconds (bats 1.8.0 and later).
  export BATS_TEST_TIMEOUT=300
}

setup() {
  load helpers
  acceptance_guard
  acc_init
}

@test "AC-4.9: every CLI command of the capability matrix exists in the installed CLI; the cells without the capability are counted" {
  run python3 -I "$ACC_DRIVE" matrix --cli "$(cat "$ACC_DIR/state/cli-bin")/linux-setup" \
    --none-count-file "$ACC_DIR/state/matrix-none-count"
  echo "$output"
  acc_note "- capability matrix: $(cat "$ACC_DIR/state/matrix-none-count" 2> /dev/null || printf '?') cells say an interface offers none (counted, not judged)"
  [ "$status" -eq 0 ]
}
