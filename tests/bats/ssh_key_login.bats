#!/usr/bin/env bats
# harden applies the SSH baseline (PasswordAuthentication no, PermitRootLogin
# no) only where the invoking user can log in over SSH with a key, as
# scripts/check-ssh-key-login.sh answers it; everywhere else it leaves SSH
# exactly as it is (no drop-in written or removed, no reload) and a finding
# says why and what to do. The plan, made as root like the daemon's Preview,
# says the same before consent. tests/python/test_check_ssh_key_login.py
# tests the check itself.
#
# sshd is a stub: -T prints the effective configuration of
# fixtures/sshd-T-key-login.txt (sshd(8)), -t succeeds. getent names a home
# below $STUB for the user who runs the tests, so no test writes into a real
# home; the key is made at test time. sysctl --system is the last call of
# harden before its SSH step: $STUB/sysctl.hook, when there is one, runs
# with it, to change the key between the two answers of a run.
# Runs as root on the disposable CI runner; skipped everywhere else,
# because harden installs below /etc and /usr/local/lib.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  cat > "$STUB/sysctl" <<EOF
#!/usr/bin/env bash
echo "sysctl \$*" >> "$CALLS"
if [ -f "$STUB/sysctl.hook" ]; then
  bash "$STUB/sysctl.hook"
fi
exit 0
EOF
  chmod +x "$STUB/sysctl"
  cat > "$STUB/sshd" <<EOF
#!/usr/bin/env bash
echo "sshd \$*" >> "$CALLS"
if [ "\$1" = "-T" ]; then
  cat "$BATS_TEST_DIRNAME/fixtures/sshd-T-key-login.txt"
fi
exit 0
EOF
  chmod +x "$STUB/sshd"
  USER_NAME="$(id -un)"
  FAKE_HOME="$STUB/home"
  mkdir -m 0755 "$FAKE_HOME"
  cat > "$STUB/getent" <<EOF
#!/usr/bin/env bash
if [ "\$#" -eq 3 ] && [ "\$1" = passwd ] && [ "\$2" = -- ] && [ "\$3" = "$USER_NAME" ]; then
  printf '%s:x:%s:%s::%s:/bin/bash\n' "$USER_NAME" "$(id -u)" "$(id -g)" "$FAKE_HOME"
  exit 0
fi
exec /usr/bin/getent "\$@"
EOF
  chmod +x "$STUB/getent"
  # harden runs without python3 (its reports are not looked at here, the
  # run JSON is written with jq); the plan needs it for its JSON.
  mkdir "$STUB/harden-only"
  printf '#!/usr/bin/env bash\necho "python3 $*" >> "%s"\nexit 0\n' "$CALLS" > "$STUB/harden-only/python3"
  chmod +x "$STUB/harden-only/python3"
  HARDEN_PATH="$STUB:$STUB/harden-only:$PATH"
  ssh-keygen -q -t ed25519 -N "" -C "ssh-key-login-test" -f "$STUB/key"
  KEYS="$FAKE_HOME/.ssh/authorized_keys"
  # The test's own drop-in in place of the baseline, to see that harden
  # leaves one that is there.
  printf '# put there by ssh_key_login.bats\n' > "$STUB/kept.conf"
  # Each test starts without the drop-in, whatever an earlier file left.
  sudo rm -f /etc/ssh/sshd_config.d/00-linux-setup.conf
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  sudo rm -f /etc/ssh/sshd_config.d/00-linux-setup.conf
  sudo rm -f /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
  sudo rm -f /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf
  sudo rm -f /etc/systemd/system/linux-setupd.service
  sudo rm -rf "$STUB"
}

give_the_user_a_key() {
  install -d -m 0700 "$FAKE_HOME/.ssh"
  install -m 0600 "$STUB/key.pub" "$KEYS"
}

DROPIN=/etc/ssh/sshd_config.d/00-linux-setup.conf

# Runs provision-security.sh as root with the stubs, through sudo (SUDO_USER
# names the user who runs the tests) unless the first argument is
# --without-sudo-user; leaves the path of that run's JSON in $RUN_JSON.
provision() {
  local unset_sudo_user=()
  if [ "$1" = "--without-sudo-user" ]; then
    unset_sudo_user=(-u SUDO_USER)
    shift
  fi
  run sudo env "${unset_sudo_user[@]}" PATH="$HARDEN_PATH" bash "$REPO_ROOT/scripts/provision-security.sh" "$@"
  [ "$status" -eq 0 ]
  RUN_JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$RUN_JSON" ]
}

# The findings of this run with the id $1, as a JSON array.
finding() {
  sudo jq -c --arg id "$1" '[.findings // [] | .[] | select(.id == $id)]' "$RUN_JSON"
}

# The plan as root, through sudo; leaves the SSH entry in $SSH_ENTRY.
plan_as_root() {
  run sudo env PATH="$STUB:$PATH" LS_PLAN_OUT="$STUB/plan.json" \
    bash "$REPO_ROOT/scripts/provision-security.sh" plan
  [ "$status" -eq 0 ]
  SSH_ENTRY="$(sudo jq -c --arg dst "$DROPIN" '[.actions[] | select(.target == $dst)]' "$STUB/plan.json")"
  [ "$(jq 'length' <<<"$SSH_ENTRY")" -eq 1 ]
}

# No call of sshd -t and no reload of sshd in this run.
ssh_left_alone() {
  run grep -E "^sshd -t|^systemctl (reload|restart) (sshd|ssh)" "$CALLS"
  [ "$status" -ne 0 ]
}

@test "harden applies the SSH baseline when the invoking user can log in with a key" {
  give_the_user_a_key
  provision harden
  cmp "$REPO_ROOT/security/config/ssh/00-linux-setup.conf" "$DROPIN"
  grep -q "^systemctl reload sshd" "$CALLS"
  [ "$(finding ssh.baseline_not_applied | jq 'length')" -eq 0 ]
}

@test "harden leaves SSH as it is when the invoking user has no key, and says why" {
  provision harden
  [ ! -e "$DROPIN" ]
  ssh_left_alone
  local kept
  kept="$(finding ssh.baseline_not_applied)"
  [ "$(jq 'length' <<<"$kept")" -eq 1 ]
  [ "$(jq -r '.[0].severity' <<<"$kept")" = "high" ]
  [ "$(jq -r '.[0].status' <<<"$kept")" = "unfixed" ]
  [ "$(jq -r '.[0].source' <<<"$kept")" = "ssh" ]
  local title
  title="$(jq -r '.[0].title' <<<"$kept")"
  [[ "$title" == "SSH baseline not applied, SSH left as it was: key login over SSH as $USER_NAME is not confirmed (no: $USER_NAME has no usable public key in $KEYS, ${KEYS}2). To apply it, make key login over SSH as $USER_NAME work"* ]]
  [[ "$title" == *"check it with sudo bash scripts/check-ssh-key-login.sh $USER_NAME and run harden again." ]]
  [[ "$(jq -r '.[0].detail' <<<"$kept")" == *"did not reload sshd"* ]]
}

@test "harden keeps a drop-in that is there when key login is not confirmed" {
  sudo install -D -m 0644 "$STUB/kept.conf" "$DROPIN"
  provision harden
  sudo cmp "$STUB/kept.conf" "$DROPIN"
  ssh_left_alone
  [ "$(finding ssh.baseline_not_applied | jq 'length')" -eq 1 ]
}

@test "harden run as root without sudo leaves SSH as it is and says to run it through sudo" {
  provision --without-sudo-user harden
  [ ! -e "$DROPIN" ]
  ssh_left_alone
  local title
  title="$(finding ssh.baseline_not_applied | jq -r '.[0].title')"
  [[ "$title" == "SSH baseline not applied, SSH left as it was: key login over SSH as root is not confirmed (no: root has uid 0, and the SSH baseline switches root login off (PermitRootLogin no)). To apply it, run harden through sudo as the user who logs in over SSH with a key"* ]]
}

@test "harden without an SSH server leaves SSH as it is and reports no lock-out" {
  # PATH without sshd: the stub goes, and /usr/sbin is replaced by links to
  # everything in it but sshd.
  rm -f "$STUB/sshd"
  mkdir "$STUB/sbin"
  local f
  for f in /usr/sbin/*; do
    [ "${f##*/}" = "sshd" ] || ln -s "$f" "$STUB/sbin/${f##*/}"
  done
  give_the_user_a_key
  HARDEN_PATH="$STUB:$STUB/harden-only:$STUB/sbin:/usr/local/bin:/usr/bin:/bin"
  provision harden
  [ ! -e "$DROPIN" ]
  ssh_left_alone
  local info
  info="$(finding ssh.baseline_not_applied)"
  [ "$(jq 'length' <<<"$info")" -eq 1 ]
  [ "$(jq -r '.[0].severity' <<<"$info")" = "info" ]
  [ "$(jq -r '.[0].status' <<<"$info")" = "ok" ]
  [[ "$(jq -r '.[0].title' <<<"$info")" == "SSH baseline not applied: no SSH server was installed when harden started"* ]]
}

@test "a key that appears during the run does not apply the baseline: the answer at the start counts" {
  printf 'install -d -m 0700 "%s" && install -m 0600 "%s" "%s"\n' \
    "$FAKE_HOME/.ssh" "$STUB/key.pub" "$KEYS" > "$STUB/sysctl.hook"
  provision harden
  # The hook ran as root: its directory is root's.
  sudo test -f "$KEYS"
  [ ! -e "$DROPIN" ]
  ssh_left_alone
  [[ "$(finding ssh.baseline_not_applied | jq -r '.[0].title')" == *"(no: $USER_NAME has no usable public key in "* ]]
}

@test "a key that is gone before the SSH step keeps SSH as it is: the answer then counts too" {
  give_the_user_a_key
  printf 'rm -f "%s"\n' "$KEYS" > "$STUB/sysctl.hook"
  provision harden
  [ ! -e "$KEYS" ]
  [ ! -e "$DROPIN" ]
  ssh_left_alone
  [[ "$(finding ssh.baseline_not_applied | jq -r '.[0].title')" == *"(no: $USER_NAME has no usable public key in "* ]]
}

@test "the preview as root says that harden leaves SSH as it is, and why" {
  plan_as_root
  [ "$(jq -r '.[0].action' <<<"$SSH_ENTRY")" = "unchanged" ]
  [ "$(jq -r '.[0].type' <<<"$SSH_ENTRY")" = "config" ]
  [ "$(jq -r '.[0].note' <<<"$SSH_ENTRY")" = "Not applied: harden leaves SSH as it is, because key login over SSH as $USER_NAME is not confirmed (no: $USER_NAME has no usable public key in $KEYS, ${KEYS}2). The SSH baseline switches off password login and root login over SSH, so applying it could end SSH access. To apply it, make key login over SSH as $USER_NAME work (for example with a public key in ~$USER_NAME/.ssh/authorized_keys), check it with sudo bash scripts/check-ssh-key-login.sh $USER_NAME and run harden again." ]
  # The plan changes nothing and asks sshd only for its configuration.
  [ ! -e "$DROPIN" ]
  ssh_left_alone
}

@test "the preview as root says that harden applies the baseline, and that it checked key login" {
  give_the_user_a_key
  plan_as_root
  [ "$(jq -r '.[0].action' <<<"$SSH_ENTRY")" = "create" ]
  [ "$(jq -r '.[0].note' <<<"$SSH_ENTRY")" = "Switches off password login and root login over SSH (PasswordAuthentication no, PermitRootLogin no). Key login as a user other than root must work before applying: on a machine reached over SSH only with a password or only as root, applying ends that access. Checked for this preview: $USER_NAME can log in over SSH with a key from $KEYS." ]
  [ ! -e "$DROPIN" ]
}
