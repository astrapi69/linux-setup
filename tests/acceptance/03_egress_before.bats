#!/usr/bin/env bats
# AC-3.5, before harden (server job only): the destinations the case after
# harden uses (21_server_egress.bats) are reachable from the fresh runner,
# so that a refusal after harden is the firewall's and not the network's.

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

@test "AC-3.5: before harden, github.com is reachable on 443/tcp and on 22/tcp, archive.ubuntu.com on 80/tcp" {
  acc_out_connect github.com 443
  acc_out_connect github.com 22
  acc_out_connect archive.ubuntu.com 80
}
