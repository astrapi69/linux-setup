# Loaded by the bats files that run the SSH password fix
# (ssh.password_auth_enabled) for what it does to sshd_config. The fix asks
# scripts/check-ssh-key-login.sh first and goes on only on its yes
# (tests/bats/ssh_fix_key_login.bats), so these files give the check one.

load ssh_unit_stub

# give_the_check_a_yes <dir> <calls log>: the user who runs the tests can
# log in over SSH with a key, as the check sees it: give_the_user_a_key_login
# below, and a systemctl in <dir> whose show answers for the SSH unit as
# openssh-server's ssh.service does (write_systemctl_stub). The caller's
# sshd stub answers sshd -T -C with fixtures/sshd-T-key-login.txt.
give_the_check_a_yes() {
  give_the_user_a_key_login "$1"
  write_systemctl_stub "$1" "$2"
}

# give_the_user_a_key_login <dir>: the same without the systemctl, for a
# caller whose own systemctl stand-in answers systemctl show for the SSH
# unit (ssh_reload_host.bash). getent names a home below <dir> for the user
# who runs the tests, with a key made now in its ~/.ssh/authorized_keys, so
# no test writes into a real home; <dir>/sshd_config holds
# PubkeyAuthentication yes (pass it as LS_SSHD_CONFIG).
give_the_user_a_key_login() {
  local dir="$1" user home
  user="$(id -un)"
  home="$dir/home"
  mkdir -m 0755 "$home"
  cat > "$dir/getent" <<EOF
#!/usr/bin/env bash
if [ "\$#" -eq 3 ] && [ "\$1" = passwd ] && [ "\$2" = -- ] && [ "\$3" = "$user" ]; then
  printf '%s:x:%s:%s::%s:/bin/bash\n' "$user" "$(id -u)" "$(id -g)" "$home"
  exit 0
fi
exec /usr/bin/getent "\$@"
EOF
  chmod +x "$dir/getent"
  ssh-keygen -q -t ed25519 -N "" -C "key-login-yes" -f "$dir/key"
  install -d -m 0700 "$home/.ssh"
  install -m 0600 "$dir/key.pub" "$home/.ssh/authorized_keys"
  printf 'PubkeyAuthentication yes\n' > "$dir/sshd_config"
}
