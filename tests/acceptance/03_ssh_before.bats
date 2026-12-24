#!/usr/bin/env bats
# AC-1.1, first half: before harden, a login over SSH with a key works for
# the runner's user. Harden ends password login and root login over SSH
# (docs/wiki/Hardening-Guide.md, SSH baseline: "key login as a user other
# than root must work before harden runs"), so the run prepares what the
# wiki asks of the user: openssh-server (the wiki's installer when the image
# lacks it) and a key pair, generated here under RUNNER_TEMP and never
# committed. The second half, after harden, is in 08_remote_safe.bats.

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

@test "AC-1.1: before harden, the runner's user logs in over SSH with a key" {
  local key unit
  if ! acc_pkg_installed openssh-server; then
    # The installer the Hardening Guide names, as it writes it.
    (cd "$REPO_ROOT" && bash scripts/install-openssh-server.sh)
    acc_note "- openssh-server was not on the image: installed with bash scripts/install-openssh-server.sh"
  fi
  acc_pkg_installed openssh-server
  unit="$(acc_sshd_unit)"
  if ! acc_unit_active "$unit"; then
    sudo systemctl start "$unit"
    acc_note "- $unit was not running on the image: started with systemctl start $unit"
  fi
  key="$(acc_ssh_key)"
  rm -f -- "$key" "$key.pub"
  ssh-keygen -q -t ed25519 -N '' -C acceptance-run -f "$key"
  mkdir -p "$HOME/.ssh"
  chmod 700 "$HOME/.ssh"
  cat -- "$key.pub" >> "$HOME/.ssh/authorized_keys"
  chmod 600 "$HOME/.ssh/authorized_keys"
  # sshd refuses keys below a home directory that others can write
  # (StrictModes, sshd_config(5)).
  chmod go-w "$HOME"
  run acc_ssh id -un
  echo "$output"
  [ "$status" -eq 0 ]
  [ "${lines[${#lines[@]} - 1]}" = "$(id -un)" ]
  acc_ssh_offered_methods > "$ACC_DIR/state/ssh-methods-before"
  acc_note "- sshd offers before harden: $(cat "$ACC_DIR/state/ssh-methods-before")"
}

@test "AC-1.2: before harden, the other host reaches SSH and the other listening port (the control of the case after harden)" {
  acc_netns_up
  acc_listener_start
  acc_listener_alive
  acc_ns_connect 22
  acc_ns_connect "$ACC_LISTEN_PORT"
}
