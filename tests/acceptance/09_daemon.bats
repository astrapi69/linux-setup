#!/usr/bin/env bats
# #62, polkit enforcement in the D-Bus daemon, after harden.
# AC-1.3: the daemon is on the system bus and Version answers.
# AC-1.4: a caller without authorization (the runner's user, no polkit
#   agent) is refused for every method that changes the machine (Harden,
#   Fix, RestoreBackup, SetSettings) with AccessDenied (GUI page, "D-Bus
#   interface": "A refused or cancelled authentication ends the call with
#   AccessDenied"), and the refused calls change nothing. The refusal is
#   polkit's own: the daemon's text "not authorized for <action>"
#   (backend/auth.py), not "polkit unavailable", which it sends when it
#   could not ask polkit at all.
# AC-1.5: root is served: a guarded method called as root is answered by
#   the method itself.
# Whether the read methods need authorization is not asserted here (the
# GUI cases run them with and without it).

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  # The limit of each case in seconds (bats 1.8.0 and later); each D-Bus
  # call has its own (--reply-timeout).
  export BATS_TEST_TIMEOUT=900
}

setup() {
  load helpers
  acceptance_guard
  acc_init
  DEST=org.astrapi.LinuxSetup1
  OBJ=/org/astrapi/LinuxSetup1
}

# call <method> <dbus-send arguments>...: call a method of the daemon with
# dbus-send, which prints the error name of an error reply.
call() {
  local method="$1"
  shift
  dbus-send --system --print-reply --reply-timeout=120000 --dest="$DEST" "$OBJ" "$DEST.$method" "$@"
}

@test "AC-1.3: the daemon is on the system bus after harden and answers Version" {
  [ "$(systemctl is-enabled linux-setupd.service)" = enabled ]
  acc_unit_active linux-setupd.service
  busctl --system status "$DEST"
  run busctl --system call "$DEST" "$OBJ" "$DEST" Version
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == 's "'* ]]
  acc_note "- daemon Version: $output"
}

@test "AC-1.4: without authorization Harden, Fix, RestoreBackup and SetSettings end with AccessDenied and change nothing" {
  local backup target bad=0
  acc_config_snapshot "$ACC_DIR/state/daemon-before.sha256"
  # A real backup and its file, so that only the authorization can refuse
  # the restore.
  backup="$(sudo find /var/backups/linux-setup -maxdepth 1 -type f -name 'user.rules_*' -printf '%f\n' | sort | tail -n 1)"
  target=/etc/ufw/user.rules
  if [ -z "$backup" ]; then
    backup="$(sudo find /var/backups/linux-setup -maxdepth 1 -type f -printf '%f\n' | sort | tail -n 1)"
  fi
  echo "backup for RestoreBackup: ${backup:-none}"
  for spec in "Harden string:$ACC_PROFILE" "Fix string:firewall.disabled" \
    "RestoreBackup string:${backup:-none} string:$target" "SetSettings string:updates.auto string:false"; do
    # shellcheck disable=SC2086
    run call $spec
    echo "$spec: status $status: $output"
    acc_note "- unauthorized $spec: $output"
    if [ "$status" -eq 0 ] ||
      [[ "$output" != *"Error org.freedesktop.DBus.Error.AccessDenied: not authorized for org.astrapi.linux-setup.manage"* ]]; then
      bad=$((bad + 1))
    fi
  done
  acc_config_snapshot "$ACC_DIR/state/daemon-after.sha256"
  acc_diff "$ACC_DIR/state/daemon-before.sha256" "$ACC_DIR/state/daemon-after.sha256"
  [ "$bad" -eq 0 ]
}

@test "AC-1.5: root is served: SetSettings as root is answered by the method (an unknown key is refused as invalid, not as unauthorized)" {
  acc_config_snapshot "$ACC_DIR/state/daemon-root-before.sha256"
  run sudo dbus-send --system --print-reply --reply-timeout=120000 --dest="$DEST" "$OBJ" "$DEST.SetSettings" \
    string:acceptance.no-such-key string:1
  echo "$output"
  acc_note "- root SetSettings with an unknown key: $output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Error org.freedesktop.DBus.Error.InvalidArgs"* ]]
  acc_config_snapshot "$ACC_DIR/state/daemon-root-after.sha256"
  acc_diff "$ACC_DIR/state/daemon-root-before.sha256" "$ACC_DIR/state/daemon-root-after.sha256"
}
