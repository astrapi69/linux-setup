#!/usr/bin/env bats
# AC-2.14: audit after harden. The findings harden resolves are gone: every
# finding the fresh audit had for what the image lacked (02_audit_fresh.bats
# measured them with the system's own tools), and the findings of the
# baseline items harden installs (docs/wiki/Audit-&-Reporting.md, "How
# findings are produced").

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  # The limit of each case in seconds (bats 1.8.0 and later): an audit.
  export BATS_TEST_TIMEOUT=2100
}

setup() {
  load helpers
  acceptance_guard
  acc_init
}

@test "AC-2.14: audit after harden exits 0 and writes its JSON" {
  local rc=0
  acc_audit "$ACC_DIR/logs/audit-after.log" || rc=$?
  printf '%s\n' "$ACC_RUN_JSON" > "$ACC_DIR/state/audit-after.json.path"
  acc_note "- audit after harden: exit $rc, run JSON ${ACC_RUN_JSON:-none}"
  [ "$rc" -eq 0 ]
  [ -n "$ACC_RUN_JSON" ]
  sudo jq -e '.mode == "audit"' "$ACC_RUN_JSON"
  acc_finding_ids "$ACC_RUN_JSON" | sort -u > "$ACC_DIR/state/audit-after.ids"
  acc_note "- findings left after harden: $(paste -sd' ' "$ACC_DIR/state/audit-after.ids")"
}

@test "AC-2.14: the findings harden resolves are gone after harden" {
  local id gone=() still=0 p
  if [ -s "$ACC_DIR/state/audit-fresh.expected" ]; then
    mapfile -t gone < "$ACC_DIR/state/audit-fresh.expected"
  fi
  gone+=(firewall.disabled ssh.permitrootlogin ssh.password_auth_enabled ssh.maxauthtries ssh.x11forwarding
    updates.APT::Periodic::Update-Package-Lists updates.APT::Periodic::Unattended-Upgrade apparmor.disabled
    service.not_running.auditd.service service.not_running.fail2ban.service service.not_running.security-check.timer)
  for p in lynis rkhunter chkrootkit ufw fail2ban lsof iproute2 logrotate mailutils auditd audispd-plugins; do
    gone+=("package.missing.$p")
  done
  if [ "$ACC_PROFILE" != minimal ]; then
    gone+=(package.missing.falco aide.not_initialized)
  fi
  for id in "${gone[@]}"; do
    if grep -qxF -- "$id" "$ACC_DIR/state/audit-after.ids"; then
      echo "still named after harden: $id" >&2
      still=$((still + 1))
    fi
  done
  if grep -E '^sysctl\.' "$ACC_DIR/state/audit-after.ids" >&2; then
    still=$((still + 1))
  fi
  [ "$still" -eq 0 ]
}
