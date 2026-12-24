#!/usr/bin/env bats
# AC-4.16, goal 4 of the roadmap, "honest docs": every command of a code
# block of docs/wiki/Quick-Start.md works as written on a fresh machine, in
# the page's order (own job, quickstart-2404). One case per section of the
# page; the commands are read from the page at run time (drive.py
# quickstart-commands --section) and run by acc_quickstart_run, which says
# how the clone, "cd linux-setup" and xdg-open are measured. This file runs
# steps 1 to 4; 31_quickstart_poetry_make.bats runs step 5 and the make
# targets, after the workflow has installed Poetry and the libraries Qt
# needs.

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  # The limit of each case in seconds (bats 1.8.0 and later): step 3 is a
  # harden.
  export BATS_TEST_TIMEOUT=2800
}

setup() {
  load helpers
  acceptance_guard
  acc_init
}

@test "AC-4.16: Quick Start step 1, clone the repository, works as written" {
  acc_quickstart_run "Step 1" step1
}

@test "AC-4.16: Quick Start step 2, the preview, works as written" {
  acc_quickstart_run "Step 2" step2
}

@test "AC-4.16: Quick Start step 3, the provisioner, works as written" {
  acc_quickstart_run "Step 3" step3
}

@test "AC-4.16: Quick Start step 4, the report it opens is there" {
  acc_quickstart_run "Step 4" step4
}
