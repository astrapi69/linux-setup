#!/usr/bin/env bats
# AC-2.17, Phase 2 exit criterion "audit reports deviations as findings":
# a baseline item turned off by hand becomes a finding with its documented
# id, the documented remedy removes it, and the next audit no longer names
# it. The audits are quick audits (sudo bash scripts/provision-security.sh
# audit --quick, CLI reference). The remedies, as the CLI reference says:
# firewall.disabled has a fix; a sysctl key has none ("all others are
# informational"), harden puts the baseline back; for password login kept
# on by a drop-in the fix is reported as not applied and names that drop-in,
# and harden puts the drop-in back.

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  # The limit of each case in seconds (bats 1.8.0 and later): quick
  # audits, fixes and one harden.
  export BATS_TEST_TIMEOUT=3600
}

setup() {
  load helpers
  acceptance_guard
  acc_init
}

# names <run json> <id>: the run recorded the finding.
names() {
  acc_has_finding "$1" "$2"
}

# fix <id>: the fix as the CLI reference writes it; its run JSON in
# ACC_RUN_JSON.
fix() {
  local before rc=0
  before="$(mktemp)"
  acc_run_names "$before"
  (cd "$REPO_ROOT" && sudo timeout --kill-after=60 "$ACC_LIMIT_SHORT" bash scripts/provision-security.sh fix --fix "$1") \
    > "$ACC_DIR/logs/fix-$1.log" 2>&1 || rc=$?
  if [ "$rc" -eq 124 ]; then acc_note "- fix $1: stopped after ${ACC_LIMIT_SHORT}s"; fi
  ACC_RUN_JSON="$(acc_new_run "$before" || true)"
  rm -f -- "$before"
  return "$rc"
}

@test "AC-2.17: the firewall turned off is named firewall.disabled, the fix turns it on, the next audit no longer names it" {
  sudo ufw disable
  acc_audit "$ACC_DIR/logs/audit-deviation-firewall.log" --quick
  names "$ACC_RUN_JSON" firewall.disabled
  fix firewall.disabled
  sudo jq -e '(.fix_applied | tostring) == "true"' "$ACC_RUN_JSON"
  grep -qx 'Status: active' < <(sudo ufw status)
  acc_audit "$ACC_DIR/logs/audit-deviation-firewall-after.log" --quick
  if names "$ACC_RUN_JSON" firewall.disabled; then false; fi
}

@test "AC-2.17: a sysctl key and password login turned on by hand are named; the SSH fix says the drop-in keeps it; harden removes both" {
  local dropin=/etc/ssh/sshd_config.d/00-linux-setup.conf main_before="$ACC_DIR/state/sshd_config.before-deviation"
  sudo sysctl -w kernel.kptr_restrict=0
  sudo sed -i 's/^PasswordAuthentication no$/PasswordAuthentication yes/' "$dropin"
  [ "$(acc_sshd_option passwordauthentication)" = yes ]
  acc_audit "$ACC_DIR/logs/audit-deviation-sysctl-ssh.log" --quick
  names "$ACC_RUN_JSON" sysctl.kernel.kptr_restrict
  names "$ACC_RUN_JSON" ssh.password_auth_enabled
  # The fix: not applied, the drop-in named, sshd_config as it was.
  sudo cat /etc/ssh/sshd_config > "$main_before"
  fix ssh.password_auth_enabled
  sudo jq -r '.fix_error // empty' "$ACC_RUN_JSON"
  sudo jq -e '(.fix_applied | tostring) == "false"' "$ACC_RUN_JSON"
  sudo jq -e --arg d "$dropin" '(.fix_error // "") | contains($d)' "$ACC_RUN_JSON"
  sudo cmp -- /etc/ssh/sshd_config "$main_before"
  # harden puts both back.
  acc_harden "$ACC_DIR/logs/harden-deviation.log"
  [ "$(sudo sysctl -n kernel.kptr_restrict)" = 2 ]
  [ "$(acc_sshd_option passwordauthentication)" = no ]
  sudo cmp -- "$REPO_ROOT/security/config/ssh/00-linux-setup.conf" "$dropin"
  acc_audit "$ACC_DIR/logs/audit-deviation-sysctl-ssh-after.log" --quick
  if names "$ACC_RUN_JSON" sysctl.kernel.kptr_restrict; then false; fi
  if names "$ACC_RUN_JSON" ssh.password_auth_enabled; then false; fi
}
