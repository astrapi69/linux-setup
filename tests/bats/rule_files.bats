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

@test "PIN harden installs the audit rules but never loads them" {
  run_harden
  sudo test -f /etc/audit/rules.d/linux-setup.rules
  # PIN: no augenrules call at all.
  run grep '^augenrules' "$CALLS"
  [ "$status" -ne 0 ]
}

@test "PIN the two installers name the audit rules differently" {
  run_installer install-auditd.sh
  # PIN: install-auditd.sh writes 99-linux-setup.rules, harden linux-setup.rules.
  sudo test -f /etc/audit/rules.d/99-linux-setup.rules
  run sudo test -f /etc/audit/rules.d/linux-setup.rules
  [ "$status" -ne 0 ]
}

@test "PIN install-auditd.sh leaves the file of the other installer next to its own" {
  plant /etc/audit/rules.d/linux-setup.rules
  run_installer install-auditd.sh
  # PIN: both files are left, so the rules are loaded twice.
  sudo test -f /etc/audit/rules.d/linux-setup.rules
  sudo test -f /etc/audit/rules.d/99-linux-setup.rules
}

# --- Falco local rules ---------------------------------------------------

@test "PIN harden writes the Falco local rules before the package is installed" {
  run_harden
  # PIN: present at the time of the install call.
  run grep -E '^apt-get install .*falco' "$CALLS"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[local_rules=present]"* ]]
}

@test "PIN the apt-get install of falco passes no conffile option" {
  run_harden
  run grep -E '^apt-get install .*falco' "$CALLS"
  [ "$status" -eq 0 ]
  # PIN: no --force-confold.
  [[ "$output" != *"force-conf"* ]]
}

@test "PIN install-falco.sh copies the rules under a name Falco does not read" {
  run_installer install-falco.sh
  # PIN: falco.yaml reads falco_rules.local.yaml, the installer wrote the underscore name.
  sudo test -f /etc/falco/falco_rules_local.yaml
  run sudo test -f /etc/falco/falco_rules.local.yaml
  [ "$status" -ne 0 ]
}
