#!/usr/bin/env bats
# Phase 1 exit criterion, "a harden run is safe on a remote host", after
# harden.
# AC-1.1, second half: the key login of 03_ssh_before.bats still works,
#   sshd -t passes, the SSH unit is active.
# AC-1.2: the firewall lets SSH in and keeps other incoming connections
#   out, measured from a network namespace on a veth link: a second host
#   whose packets enter through an interface UFW filters (UFW accepts
#   everything on the loopback interface, so a connection to 127.0.0.1
#   shows nothing). The namespace and the link were made, and the other
#   port measured as reachable, before harden (03_ssh_before.bats).
# AC-2.7, live: the running sshd, not only sshd -T, offers no password
#   login any more.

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

@test "AC-1.1: after harden, the same key login works, sshd -t passes, the SSH unit is active" {
  run acc_ssh id -un
  echo "$output"
  [ "$status" -eq 0 ]
  [ "${lines[${#lines[@]} - 1]}" = "$(id -un)" ]
  sudo sshd -t
  acc_unit_active "$(acc_sshd_unit)"
}

@test "AC-1.2: from another host, SSH is let in and another listening port is kept out" {
  local user
  user="$(id -un)"
  # The listener of 03_ssh_before.bats still runs on the host side.
  acc_listener_alive
  # SSH: a login over the veth link with the run's key.
  run sudo ip netns exec "$ACC_NETNS" sudo -u "$user" ssh -i "$(acc_ssh_key)" -o IdentitiesOnly=yes \
    -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$ACC_DIR/ssh/known_hosts_ns" \
    -o ConnectTimeout=20 "$user@$ACC_HOST_IP" id -un
  echo "$output"
  [ "$status" -eq 0 ]
  [ "${lines[${#lines[@]} - 1]}" = "$user" ]
  # Another port: the listener is not reached.
  run acc_ns_connect "$ACC_LISTEN_PORT"
  echo "connect to $ACC_HOST_IP:$ACC_LISTEN_PORT from the namespace: status $status, $output"
  [ "$status" -ne 0 ]
  sudo ufw status verbose
}

@test "AC-2.7: the running sshd offers no password login after harden" {
  local before after
  before="$(cat "$ACC_DIR/state/ssh-methods-before")"
  after="$(acc_ssh_offered_methods)"
  acc_note "- sshd offers after harden: $after (before: $before)"
  echo "before: $before; after: $after"
  # keyboard-interactive is not asserted: the drop-in leaves it as it is,
  # and the check reports it as ssh.kbd_interactive_with_pam (Hardening
  # Guide); its value is in the step summary.
  [[ ",$after," != *,password,* ]]
  [[ ",$after," == *,publickey,* ]]
}
