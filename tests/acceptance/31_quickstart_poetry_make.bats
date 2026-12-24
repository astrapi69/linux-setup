#!/usr/bin/env bats
# AC-4.16, second part: step 5 (the GUI) and the make targets of
# docs/wiki/Quick-Start.md, in the page's order, after the workflow has
# installed Poetry (the wiki assumes it) and the libraries Qt needs. One
# case per section, the commands read from the page at run time
# (acc_quickstart_run). poetry run linux-setup-gui runs on an Xvfb started
# for this file and counts as working when it still runs after 15 seconds.

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  acc_xvfb_start
  # The limit of each case in seconds (bats 1.8.0 and later): make test
  # and make audit.
  export BATS_TEST_TIMEOUT=3600
}

setup() {
  load helpers
  acceptance_guard
  acc_init
}

teardown_file() {
  load helpers
  acceptance_guard
  acc_init
  acc_xvfb_stop
}

@test "AC-4.16: Quick Start step 5, the GUI, works as written" {
  [ -S /tmp/.X11-unix/X99 ]
  acc_quickstart_run "Step 5" step5
}

@test "AC-4.16: the Quick Start's make targets work as written" {
  acc_quickstart_run "make targets" make
}
