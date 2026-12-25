#!/usr/bin/env bats
# The fresh runner, before any step of the product: what the image brings,
# recorded as facts for the step summary (no criterion), and the state the
# later cases compare with. See tests/acceptance/README.md.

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

@test "facts: the fresh runner before any step of the product" {
  local p state
  acc_note "#### Fresh machine, $(date -u +%FT%TZ)"
  acc_note "- image ${ImageOS:-?} ${ImageVersion:-?}; $(. /etc/os-release && printf '%s' "$PRETTY_NAME"); kernel $(uname -r)"
  for p in openssh-server polkitd policykit-1 ufw fail2ban auditd apparmor unattended-upgrades aide falco lynis rkhunter chkrootkit whiptail jq python3-venv xvfb; do
    state="$(dpkg-query -W -f='${db:Status-Status} ${Version}' "$p" 2>/dev/null || true)"
    acc_note "- package $p: ${state:-not installed}"
  done
  acc_note "- ufw: $(sudo ufw status 2>&1 | head -n 1 || true)"
  acc_note "- sshd unit: $(acc_sshd_unit || printf 'none') ($(systemctl is-active ssh.service 2>/dev/null || true))"
  acc_note "- polkit: $(systemctl is-active polkit.service 2>/dev/null || true)"
  acc_note "- user: $(id)"
  acc_note "- poetry on PATH: $(command -v poetry || printf 'none'); python3 $(python3 --version 2>&1)"
  acc_note "- bats: $(bats --version)"
  acc_config_snapshot "$ACC_DIR/state/fresh.sha256"
  [ -s "$ACC_DIR/state/fresh.sha256" ]
}
