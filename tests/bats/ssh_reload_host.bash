# ssh_reload_host.bash: a stand-in systemctl for the SSH unit of a host.
#
# ssh_reload_host <dir> <calls> writes <dir>/systemctl. The host it stands
# for is three files beside it, one unit name per line, each empty at the
# start:
#   <dir>/units.loaded        the units systemd has loaded (an alias is a
#                             name of its own here)
#   <dir>/units.active        the loaded units that run
#   <dir>/units.reload-fails  the running units whose reload fails
# A name without a dot is a service, as systemctl reads it (systemctl(1)).
# The stand-in logs every call to <calls> and answers is-active, reload and
# show -p LoadState as systemctl does on such a host: a reload of a unit
# systemd does not know fails with the line systemctl printed on
# ubuntu-24.04 for sshd.service ("Failed to reload sshd.service: Unit
# sshd.service not found."), a reload of a unit that does not run fails as
# well. show -p LoadState --value prints loaded or not-found. show -p
# LoadState without --value prints LoadState=loaded or LoadState=not-found;
# asked for ExecStart as well, the question of the key login check
# (scripts/check-ssh-key-login.sh), it answers for a loaded unit as
# openssh-server's ssh.service does, as ssh_unit_stub.bash does: sshd -D
# $SSHD_OPTS, with an EnvironmentFile (<dir>/default-ssh) that leaves
# SSHD_OPTS empty. show prints nothing for any other property. Every other
# command exits 0.

ssh_reload_host() {
  local dir="$1" calls="$2"
  : > "$dir/units.loaded"
  : > "$dir/units.active"
  : > "$dir/units.reload-fails"
  printf '# Options to pass to sshd\nSSHD_OPTS=\n' > "$dir/default-ssh"
  cat > "$dir/systemctl" <<EOF
#!/usr/bin/env bash
dir='$dir'
echo "systemctl \$*" >> '$calls'
unit_of() {
  case "\$1" in
    *.*) printf '%s\n' "\$1" ;;
    *) printf '%s.service\n' "\$1" ;;
  esac
}
has() {
  grep -qxF -- "\$2" "\$dir/\$1"
}
case "\$1" in
  is-active)
    shift
    quiet=false
    if [ "\$1" = --quiet ]; then
      quiet=true
      shift
    fi
    u="\$(unit_of "\$1")"
    if has units.active "\$u"; then
      \$quiet || echo active
      exit 0
    fi
    \$quiet || echo inactive
    exit 3
    ;;
  reload)
    u="\$(unit_of "\$2")"
    if ! has units.loaded "\$u"; then
      echo "Failed to reload \$u: Unit \$u not found." >&2
      exit 5
    fi
    if ! has units.active "\$u"; then
      echo "\$u is not active, cannot reload." >&2
      exit 1
    fi
    if has units.reload-fails "\$u"; then
      echo "Job for \$u failed because the control process exited with error code." >&2
      exit 1
    fi
    exit 0
    ;;
  show)
    load_state=false
    value=false
    exec_start=false
    for a in "\$@"; do
      case "\$a" in
        *LoadState*) load_state=true ;;
        --value) value=true ;;
        ExecStart) exec_start=true ;;
      esac
      last="\$a"
    done
    \$load_state || exit 0
    state=not-found
    if has units.loaded "\$(unit_of "\$last")"; then
      state=loaded
    fi
    if \$value; then
      echo "\$state"
      exit 0
    fi
    echo "LoadState=\$state"
    if \$exec_start && [ "\$state" = loaded ]; then
      printf '%s\n' 'ExecStart={ path=/usr/sbin/sshd ; argv[]=/usr/sbin/sshd -D \$SSHD_OPTS ; ignore_errors=no ; start_time=[n/a] ; stop_time=[n/a] ; pid=0 ; code=(null) ; status=0/0 }' 'Environment=' "EnvironmentFiles=\$dir/default-ssh (ignore_errors=yes)"
    fi
    exit 0
    ;;
esac
exit 0
EOF
  chmod +x "$dir/systemctl"
}

# ssh_host <kind>: fill the unit files in $SSH_HOST, the directory given
# to ssh_reload_host, for a kind of host.
#   ssh-runs        Debian, Ubuntu: ssh.service runs, ssh.socket too
#   ssh-alias-runs  ssh.service runs and sshd.service is its alias
#   sshd-runs       Fedora, Arch: sshd.service runs
#   ssh-socket-only ssh.service is loaded but does not run; ssh.socket
#                   listens and starts it at the next connection
#   ssh-reload-fails  ssh.service runs, and its reload fails
ssh_host() {
  local dir="$SSH_HOST"
  case "$1" in
    ssh-runs)
      printf 'ssh.service\nssh.socket\n' > "$dir/units.loaded"
      printf 'ssh.service\nssh.socket\n' > "$dir/units.active"
      ;;
    ssh-alias-runs)
      printf 'ssh.service\nsshd.service\nssh.socket\n' > "$dir/units.loaded"
      printf 'ssh.service\nsshd.service\nssh.socket\n' > "$dir/units.active"
      ;;
    sshd-runs)
      printf 'sshd.service\n' > "$dir/units.loaded"
      printf 'sshd.service\n' > "$dir/units.active"
      ;;
    ssh-socket-only)
      printf 'ssh.service\nssh.socket\n' > "$dir/units.loaded"
      printf 'ssh.socket\n' > "$dir/units.active"
      ;;
    ssh-reload-fails)
      printf 'ssh.service\nssh.socket\n' > "$dir/units.loaded"
      printf 'ssh.service\nssh.socket\n' > "$dir/units.active"
      printf 'ssh.service\n' > "$dir/units.reload-fails"
      ;;
    *)
      echo "ssh_host: unknown kind $1" >&2
      return 1
      ;;
  esac
}

# ssh_reloads <calls>: the reload calls of the SSH units in the log, one per
# line, whatever name they used.
ssh_reloads() {
  grep -E '^systemctl reload (ssh|sshd)(\.service)?$' "$1" || true
}

# ssh_unit_changes <calls>: the calls that start, stop, restart or kill an
# SSH unit; none of the callers may make one.
ssh_unit_changes() {
  grep -E '^systemctl (start|stop|restart|try-restart|reload-or-restart|try-reload-or-restart|kill)( .*)? (ssh|sshd)(\.service|\.socket)?$' "$1" || true
}
