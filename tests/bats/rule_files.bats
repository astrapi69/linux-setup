#!/usr/bin/env bats
# The audit rules and the Falco local rules: which file name each installer
# writes, whether the rules are loaded, and in which order the Falco package
# and its rules file arrive. Runs as root on the disposable CI runner with
# a stubbed PATH (no network, no real packages), skipped everywhere else.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt ufw systemctl rkhunter chkrootkit lynis sshd sysctl curl gpg auditctl; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # apt-get records whether the Falco local rules file exists at the moment
  # of the call, so the order of package and file can be asserted.
  cat > "$STUB/apt-get" <<EOF
#!/usr/bin/env bash
if [ -e /etc/falco/falco_rules.local.yaml ]; then s=present; else s=absent; fi
echo "apt-get \$* [local_rules=\$s]" >> "$CALLS"
exit 0
EOF
  chmod +x "$STUB/apt-get"
  # augenrules fails when the test asks for it by creating augenrules.fails.
  cat > "$STUB/augenrules" <<EOF
#!/usr/bin/env bash
echo "augenrules \$*" >> "$CALLS"
if [ -f "$STUB/augenrules.fails" ]; then
  exit 1
fi
exit 0
EOF
  chmod +x "$STUB/augenrules"
  # tee must pass stdin through: provision logs via exec > >(tee -a LOG)
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  clean_rule_files
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  clean_rule_files
  rm -rf "$STUB"
}

clean_rule_files() {
  sudo rm -f /etc/audit/rules.d/linux-setup.rules \
    /etc/audit/rules.d/99-linux-setup.rules \
    /etc/falco/falco_rules.local.yaml \
    /etc/falco/falco_rules_local.yaml
}

# Runs harden and leaves the path of that run's JSON in $RUN_JSON, taken
# from the run's own output.
run_harden() {
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" harden
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
  RUN_JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$RUN_JSON" ]
}

run_installer() {
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/$1"
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
}

# Plants a rules file as an earlier run of the other installer left it.
plant() {
  sudo mkdir -p "$(dirname "$1")"
  printf '# left by an earlier run\n' | sudo tee "$1" > /dev/null
}

# --- audit rules ---------------------------------------------------------

@test "harden loads the audit rules with augenrules after it enabled auditd" {
  run_harden
  sudo test -f /etc/audit/rules.d/linux-setup.rules
  local enable load
  enable="$(grep -n '^systemctl enable --now auditd' "$CALLS" | head -n 1 | cut -d: -f1)"
  load="$(grep -n '^augenrules --load' "$CALLS" | head -n 1 | cut -d: -f1)"
  [ -n "$enable" ]
  [ -n "$load" ]
  [ "$load" -gt "$enable" ]
}

@test "a failed audit rule load is a warning and a finding, not an abort" {
  : > "$STUB/augenrules.fails"
  run_harden
  [[ "$output" == *"augenrules --load failed"* ]]
  local finding
  finding="$(sudo jq -c '[.findings[] | select(.id == "auditd.rules_not_loaded")]' "$RUN_JSON")"
  [ "$(jq 'length' <<<"$finding")" -eq 1 ]
  [ "$(jq -r '.[0].status' <<<"$finding")" = "unfixed" ]
  [ "$(jq -r '.[0].source' <<<"$finding")" = "auditd" ]
  [ "$(jq -r '.[0].severity' <<<"$finding")" = "medium" ]
}

@test "a successful audit rule load leaves no finding" {
  run_harden
  local count
  count="$(sudo jq '[.findings[] | select(.id == "auditd.rules_not_loaded")] | length' "$RUN_JSON")"
  [ "$count" -eq 0 ]
}

@test "install-auditd.sh and harden write the audit rules under the same name" {
  run_installer install-auditd.sh
  sudo test -f /etc/audit/rules.d/linux-setup.rules
  run sudo test -f /etc/audit/rules.d/99-linux-setup.rules
  [ "$status" -ne 0 ]
  grep -q '^augenrules --load' "$CALLS"
}

@test "install-auditd.sh removes the file its older version wrote" {
  plant /etc/audit/rules.d/99-linux-setup.rules
  run_installer install-auditd.sh
  local log="$output"
  sudo test -f /etc/audit/rules.d/linux-setup.rules
  run sudo test -f /etc/audit/rules.d/99-linux-setup.rules
  [ "$status" -ne 0 ]
  [[ "$log" == *"Removed /etc/audit/rules.d/99-linux-setup.rules"* ]]
}

@test "harden removes the audit rules file an older install-auditd.sh wrote" {
  plant /etc/audit/rules.d/99-linux-setup.rules
  run_harden
  sudo test -f /etc/audit/rules.d/linux-setup.rules
  run sudo test -f /etc/audit/rules.d/99-linux-setup.rules
  [ "$status" -ne 0 ]
}

# --- Falco local rules ---------------------------------------------------

@test "harden writes the Falco local rules only after the package is installed" {
  run_harden
  run grep -E '^apt-get install .*falco' "$CALLS"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[local_rules=absent]"* ]]
  # The file is there when harden is done.
  cmp "$REPO_ROOT/security/config/falco_rules_local.yaml" /etc/falco/falco_rules.local.yaml
}

@test "the apt-get install of falco keeps a modified conffile without asking" {
  run_harden
  run grep -E '^apt-get install .*falco' "$CALLS"
  [ "$status" -eq 0 ]
  [[ "$output" == *"--force-confold"* ]]
}

@test "install-falco.sh copies the rules to the file falco.yaml reads" {
  run_installer install-falco.sh
  cmp "$REPO_ROOT/security/config/falco_rules_local.yaml" /etc/falco/falco_rules.local.yaml
  run sudo test -f /etc/falco/falco_rules_local.yaml
  [ "$status" -ne 0 ]
}

@test "install-falco.sh removes the underscore file an older version wrote and says so" {
  plant /etc/falco/falco_rules_local.yaml
  run_installer install-falco.sh
  local log="$output"
  run sudo test -f /etc/falco/falco_rules_local.yaml
  [ "$status" -ne 0 ]
  cmp "$REPO_ROOT/security/config/falco_rules_local.yaml" /etc/falco/falco_rules.local.yaml
  [[ "$log" == *"Removed /etc/falco/falco_rules_local.yaml"* ]]
}

@test "install-falco.sh restarts Falco after it deployed the rules" {
  run_installer install-falco.sh
  local last_restart
  last_restart="$(grep -n '^systemctl restart' "$CALLS" | tail -n 1 | cut -d: -f1)"
  [ -n "$last_restart" ]
  [ "$last_restart" -eq "$(grep -c . "$CALLS")" ]
}
