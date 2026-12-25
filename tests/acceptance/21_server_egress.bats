#!/usr/bin/env bats
# AC-3.5, #73, after harden --profile server: outgoing connections are
# denied except DNS, HTTP, HTTPS and NTP (Configuration & Profiles; the
# rules 53, 80/tcp, 443/tcp, 123/udp). Measured with real connections, not
# only the rule list: github.com on 443/tcp and archive.ubuntu.com on
# 80/tcp are reached (the name resolved over port 53), github.com on 22/tcp
# is not. 03_egress_before.bats showed all three reachable before harden.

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

@test "AC-3.5: after harden the server reaches 443/tcp and 80/tcp, and not 22/tcp" {
  sudo ufw status verbose
  acc_out_connect github.com 443
  acc_out_connect archive.ubuntu.com 80
  run acc_out_connect github.com 22
  echo "github.com:22 after harden: status $status $output"
  [ "$status" -ne 0 ]
}
