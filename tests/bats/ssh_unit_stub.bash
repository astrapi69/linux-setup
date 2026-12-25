# Loaded by the bats files that run scripts/check-ssh-key-login.sh with a
# stubbed PATH and need its yes. Before a yes the check asks systemd how the
# service starts sshd (systemctl show): options there apply on top of
# sshd_config, and sshd -T does not see them.

# write_systemctl_stub <dir> <calls log>: a systemctl in <dir> that logs
# each call to <calls log> as "systemctl ARGS" and succeeds, printing
# nothing; only systemctl show -p ExecStart, the check's question, answers
# for any unit as openssh-server's ssh.service does: sshd -D $SSHD_OPTS,
# with an EnvironmentFile (<dir>/default-ssh) that leaves SSHD_OPTS empty.
write_systemctl_stub() {
  local dir="$1" calls="$2"
  printf '# Options to pass to sshd\nSSHD_OPTS=\n' > "$dir/default-ssh"
  cat > "$dir/systemctl" <<EOF
#!/usr/bin/env bash
echo "systemctl \$*" >> "$calls"
case " \$* " in
  *" show "*" -p ExecStart "*)
    printf '%s\n' 'LoadState=loaded' 'ExecStart={ path=/usr/sbin/sshd ; argv[]=/usr/sbin/sshd -D \$SSHD_OPTS ; ignore_errors=no ; start_time=[n/a] ; stop_time=[n/a] ; pid=0 ; code=(null) ; status=0/0 }' 'Environment=' 'EnvironmentFiles=$dir/default-ssh (ignore_errors=yes)'
    ;;
esac
exit 0
EOF
  chmod +x "$dir/systemctl"
}
