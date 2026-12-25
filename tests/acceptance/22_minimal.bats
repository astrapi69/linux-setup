#!/usr/bin/env bats
# AC-3.6, #71, after harden --profile minimal: no Falco and no AIDE on the
# machine (Configuration & Profiles), and outgoing connections allowed.

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  # The limit of each case in seconds (bats 1.8.0 and later).
  export BATS_TEST_TIMEOUT=120
}

setup() {
  load helpers
  acceptance_guard
  acc_init
}

@test "AC-3.6: a minimal machine has no Falco, no AIDE, and allows outgoing connections" {
  local u
  if acc_pkg_installed falco; then false; fi
  for u in falco.service falco-bpf.service falco-modern-bpf.service; do
    if acc_unit_active "$u"; then false; fi
  done
  if acc_pkg_installed aide; then false; fi
  if sudo test -e /var/lib/aide/aide.db; then false; fi
  [ "$(systemctl show -p LoadState --value aide-check.timer)" = not-found ]
  grep -q '^Default: deny (incoming), allow (outgoing)' < <(sudo ufw status verbose)
  acc_out_connect github.com 22
}
