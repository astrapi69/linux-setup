#!/usr/bin/env bats
# Pin test for issue #21 / A6: chkrootkit cron sends results to external placeholder email.
# RL-002 commit 2 (fix): asserts the address is no longer hardcoded;
# mail recipient is configurable via CHKROOTKIT_MAIL_TO / security.env.
# Green after fix: notice@email.org is gone, script uses configurable variable.

setup() {
  SCRIPT="$BATS_TEST_DIRNAME/../../etc/cron.daily/chkrootkit.sh"
}

@test "chkrootkit cron does not hardcode external notice@email.org (fix)" {
  ! grep -q "notice@email.org" "$SCRIPT"
}

@test "chkrootkit cron uses configurable mail recipient (CHKROOTKIT_MAIL_TO)" {
  grep -q "CHKROOTKIT_MAIL_TO" "$SCRIPT"
}
