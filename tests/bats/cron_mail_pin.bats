#!/usr/bin/env bats
# Pin test for issue #21 / A6: chkrootkit cron sends results to external placeholder email.
# RL-002 commit 1: pins today's (defective) behaviour — the script hardcodes
# notice@email.org as recipient. Green on today's code (that is the pin).
# The fix commit flips the assertion to assert the address is no longer hardcoded.

setup() {
  SCRIPT="$BATS_TEST_DIRNAME/../../etc/cron.daily/chkrootkit.sh"
}

@test "chkrootkit cron mails to external placeholder notice@email.org (defect)" {
  grep -q "notice@email.org" "$SCRIPT"
}