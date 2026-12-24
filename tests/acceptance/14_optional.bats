#!/usr/bin/env bats
# The optional parts, after harden (docs/wiki/Security-Verification.md,
# "Optional: CIS/STIG Compliance Scan (OpenSCAP)"; Audit & Reporting:
# "USBGuard and OpenSCAP have opt-in installers").
# AC-3.7: without the opt-in, OpenSCAP is not installed and the scan says
#   how to install it.
# AC-3.8: with the opt-in (bash scripts/install-openscap.sh, as the page
#   writes it), bash scripts/compliance-scan.sh --profile cis writes its
#   report with the findings of the failed rules; wall times measured.
# AC-3.9: without the opt-in, USBGuard is not installed and no usbguard
#   finding is reported (a finding is "installed-but-not-running").
# AC-3.10: with the opt-in (bash scripts/install-usbguard.sh), USBGuard
#   runs with its policy, and the audit reports no usbguard finding.

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  # The limit of each case in seconds (bats 1.8.0 and later): an install
  # and a CIS scan. The installers run as the runner's user and call sudo
  # themselves, as the page writes them; timeout(1) could not end their
  # root children, so this limit is theirs. The scan runs as the user and
  # has its own.
  export BATS_TEST_TIMEOUT=3600
}

setup() {
  load helpers
  acceptance_guard
  acc_init
}

@test "AC-3.7: without the opt-in OpenSCAP is not installed, and the scan says how to install it" {
  local rc=0
  if acc_pkg_installed openscap-scanner || acc_pkg_installed libopenscap8 || command -v oscap; then false; fi
  (cd "$REPO_ROOT" && timeout --kill-after=60 "$ACC_LIMIT_SHORT" bash scripts/compliance-scan.sh --profile cis) \
    > "$ACC_DIR/logs/compliance-without.log" 2>&1 || rc=$?
  cat "$ACC_DIR/logs/compliance-without.log"
  acc_note "- compliance scan without OpenSCAP: exit $rc"
  [ "$rc" -ne 0 ]
  grep -qF 'install-openscap.sh' "$ACC_DIR/logs/compliance-without.log"
}

@test "AC-3.8: with the opt-in, the CIS scan writes its report with openscap findings" {
  local rc=0 start report="$HOME/tmp/linux_setup_compliance_report.json"
  start="$(acc_now)"
  (cd "$REPO_ROOT" && bash scripts/install-openscap.sh) > "$ACC_DIR/logs/install-openscap.log" 2>&1 || rc=$?
  acc_note "- install-openscap.sh: exit $rc, $(acc_seconds "$start" "$(acc_now)") s"
  cat "$ACC_DIR/logs/install-openscap.log"
  # The installer's documented refusal (its header): a release whose
  # package carries no datastream of this release ends with exit 1, the
  # message, and nothing installed.
  if [ "$rc" -eq 1 ] && grep -qF 'in the distribution packages; nothing was installed.' "$ACC_DIR/logs/install-openscap.log"; then
    acc_note "- install-openscap.sh refused as documented: no SCAP content for this release"
    if command -v oscap; then false; fi
    return 0
  fi
  [ "$rc" -eq 0 ]
  command -v oscap
  rm -f -- "$report"
  start="$(acc_now)"
  (cd "$REPO_ROOT" && timeout --kill-after=60 "$ACC_LIMIT_AUDIT" bash scripts/compliance-scan.sh --profile cis) \
    > "$ACC_DIR/logs/compliance-cis.log" 2>&1 || rc=$?
  acc_note "- compliance-scan.sh --profile cis: exit $rc, $(acc_seconds "$start" "$(acc_now)") s"
  jq -e '.findings | type == "array"' "$report"
  jq -e '[.findings[] | select(.source == "openscap")] | length > 0' "$report"
  acc_note "- openscap findings: $(jq '[.findings[] | select(.source == "openscap")] | length' "$report")"
}

@test "AC-3.9: without the opt-in USBGuard is not installed, and the audit after harden names no usbguard finding" {
  if acc_pkg_installed usbguard; then false; fi
  if grep -E '^usbguard\.' "$ACC_DIR/state/audit-after.ids"; then false; fi
}

@test "AC-3.10: with the opt-in USBGuard runs with its policy, and the audit names no usbguard finding" {
  local rc=0
  (cd "$REPO_ROOT" && bash scripts/install-usbguard.sh) > "$ACC_DIR/logs/install-usbguard.log" 2>&1 || rc=$?
  acc_note "- install-usbguard.sh: exit $rc"
  [ "$rc" -eq 0 ]
  acc_pkg_installed usbguard
  acc_unit_active usbguard.service
  [ "$(sudo stat -c '%U %a' /etc/usbguard/rules.conf)" = "root 600" ]
  local ids
  acc_audit "$ACC_DIR/logs/audit-usbguard.log" --quick
  [ -n "$ACC_RUN_JSON" ]
  ids="$(acc_finding_ids "$ACC_RUN_JSON")"
  if grep -E '^usbguard\.' <<< "$ids"; then false; fi
}
