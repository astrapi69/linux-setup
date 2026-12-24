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
# home; the key is made at test time. LS_SSHD_CONFIG names an sshd_config
# below $STUB for the Match and Include lines the check reads. sysctl
# --system is the last call of harden before its SSH step: $STUB/sysctl.hook,
# when there is one, runs with it (as root), to change the key between the
# two answers of a run.
# Runs as root on the disposable CI runner; skipped everywhere else,
# because harden installs below /etc and /usr/local/lib. The tests that run
# the check itself as root for the account of the user who runs the tests
# are here too: they need root and another account than root. systemctl
# show answers for the SSH unit as openssh-server's ssh.service does
# (ssh_unit_stub.bash).

load ssh_unit_stub

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw rkhunter chkrootkit lynis curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  write_systemctl_stub "$STUB" "$CALLS"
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
  printf 'PubkeyAuthentication yes\n' > "$STUB/sshd_config"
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
  [ -z "${ECRYPTFS_MADE:-}" ] || sudo rm -rf "$ECRYPTFS_MADE"
  [ -z "${KEPT_PID:-}" ] || kill "$KEPT_PID" 2>/dev/null || true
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
# SSH_SECOND_SESSION_NOTE of provision-security.sh, in the note of the
# preview and in the log of harden.
SECOND_SESSION_NOTE="The drop-in also allows 3 authentication attempts per connection (MaxAuthTries 3), and the Fail2ban jail of linux-setup bans an address for 24 hours after 3 failed logins within 10 minutes: a client that offers several other keys first can be cut off and banned. Before you close the session you work in, log in again with your key in a second session; reloading sshd leaves open sessions running."

# Runs provision-security.sh as root with the stubs, through sudo (SUDO_USER
# names the user who runs the tests) unless the first argument is
# --without-sudo-user; arguments of the form NAME=VALUE before the mode go
# into its environment. Leaves the path of that run's JSON in $RUN_JSON.
provision() {
  local unset_sudo_user=()
  if [ "$1" = "--without-sudo-user" ]; then
    unset_sudo_user=(-u SUDO_USER)
    shift
  fi
  local assignments=()
  while [[ "${1:-}" == *=* ]]; do
    assignments+=("$1")
    shift
  done
  run sudo env "${unset_sudo_user[@]}" PATH="$HARDEN_PATH" LS_SSHD_CONFIG="$STUB/sshd_config" \
    "${assignments[@]}" bash "$REPO_ROOT/scripts/provision-security.sh" "$@"
  [ "$status" -eq 0 ]
  RUN_JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$RUN_JSON" ]
}

# Runs scripts/check-ssh-key-login.sh as root through sudo for the user who
# runs the tests, with the stubs; its line goes to $output.
check_as_root() {
  run sudo env PATH="$STUB:$PATH" LS_SSHD_CONFIG="$STUB/sshd_config" \
    bash "$REPO_ROOT/scripts/check-ssh-key-login.sh" "$USER_NAME"
}

# Succeeds once the process whose pid file $1 is has ended, waiting up to
# five seconds.
gone() {
  local pid i
  pid="$(sudo cat "$1")"
  [ -n "$pid" ]
  for i in $(seq 50); do
    sudo kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1
  done
  echo "process $pid of the check is still there" >&2
  return 1
}

# sshd -T -C (the check, nothing else in provision-security.sh) hangs.
sshd_T_C_hangs() {
  cat > "$STUB/sshd" <<EOF
#!/usr/bin/env bash
echo "sshd \$*" >> "$CALLS"
if [ "\$1" = "-T" ] && [ "\${2:-}" = "-C" ]; then
  echo "\$\$" > "$STUB/sshd.pid"
  exec sleep 300
fi
if [ "\$1" = "-T" ]; then
  cat "$BATS_TEST_DIRNAME/fixtures/sshd-T-key-login.txt"
fi
exit 0
EOF
  chmod +x "$STUB/sshd"
}

# The findings of this run with the id $1, as a JSON array.
finding() {
  sudo jq -c --arg id "$1" '[.findings // [] | .[] | select(.id == $id)]' "$RUN_JSON"
}

# The plan as root, through sudo; arguments of the form NAME=VALUE go into
# its environment. Leaves the SSH entry in $SSH_ENTRY.
plan_as_root() {
  run sudo env PATH="$STUB:$PATH" LS_PLAN_OUT="$STUB/plan.json" LS_SSHD_CONFIG="$STUB/sshd_config" \
    "$@" bash "$REPO_ROOT/scripts/provision-security.sh" plan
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
  # Reloaded through the SSH unit (reload_ssh_unit, common.sh): the stub
  # systemctl says every unit runs, so ssh.service.
  grep -qx "systemctl reload ssh.service" "$CALLS"
  [ "$(finding ssh.baseline_not_applied | jq 'length')" -eq 0 ]
  [ "$(finding ssh.baseline_not_reloaded | jq 'length')" -eq 0 ]
  # The log says what MaxAuthTries and the Fail2ban jail mean, and to log in
  # again in a second session before closing this one.
  [[ "$output" == *"$SECOND_SESSION_NOTE"* ]]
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
  local detail
  detail="$(jq -r '.[0].detail' <<<"$kept")"
  [[ "$detail" == *"did not reload sshd"* ]]
  # The fix for ssh.password_auth_enabled asks the same check: the finding
  # says what it does without a yes.
  [[ "$detail" == *"The separate fix for ssh.password_auth_enabled asks the same check and, without a yes, switches password login off only when it is applied on its own on a terminal and its consent text is agreed to."* ]]
}

# sshd -t refuses the configuration: "always", or "with-the-baseline" only
# while the drop-in is the baseline. -T answers as in setup.
sshd_t_refuses() {
  local refuse
  case "$1" in
    always) refuse="true" ;;
    with-the-baseline) refuse="cmp -s '$REPO_ROOT/security/config/ssh/00-linux-setup.conf' '$DROPIN'" ;;
  esac
  cat > "$STUB/sshd" <<EOF
#!/usr/bin/env bash
echo "sshd \$*" >> "$CALLS"
if [ "\$1" = "-t" ] && $refuse; then
  exit 1
fi
if [ "\$1" = "-T" ]; then
  cat "$BATS_TEST_DIRNAME/fixtures/sshd-T-key-login.txt"
fi
exit 0
EOF
  chmod +x "$STUB/sshd"
}

# No reload or restart of sshd in this run.
sshd_not_reloaded() {
  run grep -E "^systemctl (reload|restart) (sshd|ssh)" "$CALLS"
  [ "$status" -ne 0 ]
}

@test "harden leaves SSH as it is when sshd -t refuses the configuration before the drop-in" {
  give_the_user_a_key
  sudo install -D -m 0644 "$STUB/kept.conf" "$DROPIN"
  sshd_t_refuses always
  provision harden
  sudo cmp "$STUB/kept.conf" "$DROPIN"
  sshd_not_reloaded
  # One sshd -t, before the drop-in; none after an install.
  [ "$(grep -c '^sshd -t' "$CALLS")" -eq 1 ]
  local kept
  kept="$(finding ssh.baseline_not_applied)"
  [ "$(jq 'length' <<<"$kept")" -eq 1 ]
  [ "$(jq -r '.[0].severity' <<<"$kept")" = "high" ]
  [ "$(jq -r '.[0].status' <<<"$kept")" = "unfixed" ]
  [ "$(jq -r '.[0].title' <<<"$kept")" = "SSH baseline not applied, SSH left as it was: sshd -t refuses the SSH configuration as it is, before the drop-in. Find what sshd refuses with sudo sshd -t, correct it and run harden again." ]
  [[ "$(jq -r '.[0].detail' <<<"$kept")" == *"did not reload sshd"* ]]
}

@test "harden puts back the drop-in that was there when sshd -t refuses the baseline" {
  give_the_user_a_key
  sudo install -D -m 0640 "$STUB/kept.conf" "$DROPIN"
  sshd_t_refuses with-the-baseline
  provision harden
  # The drop-in of before, with its mode, and sshd not reloaded.
  sudo cmp "$STUB/kept.conf" "$DROPIN"
  [ "$(sudo stat -c '%a %U %G' "$DROPIN")" = "640 root root" ]
  sshd_not_reloaded
  [ "$(grep -c '^sshd -t' "$CALLS")" -eq 2 ]
  [ "$(finding ssh.baseline_not_applied | jq -r '.[0].title')" = "SSH baseline not applied, SSH left as it was: sshd -t refuses the configuration with the drop-in, so harden put back the drop-in $DROPIN that was there before and did not reload sshd. Find what sshd refuses with sudo sshd -t and run harden again." ]
}

@test "harden puts back a link that was the drop-in when sshd -t refuses the baseline" {
  give_the_user_a_key
  sudo ln -s "$STUB/kept.conf" "$DROPIN"
  sshd_t_refuses with-the-baseline
  provision harden
  [ "$(sudo readlink "$DROPIN")" = "$STUB/kept.conf" ]
  cmp "$STUB/kept.conf" <(printf '# put there by ssh_key_login.bats\n')
  sshd_not_reloaded
  [ "$(finding ssh.baseline_not_applied | jq 'length')" -eq 1 ]
}

@test "harden removes the new drop-in when sshd -t refuses the baseline and there was none" {
  give_the_user_a_key
  sshd_t_refuses with-the-baseline
  provision harden
  [ ! -e "$DROPIN" ]
  [ ! -L "$DROPIN" ]
  sshd_not_reloaded
  [ "$(grep -c '^sshd -t' "$CALLS")" -eq 2 ]
  [ "$(finding ssh.baseline_not_applied | jq -r '.[0].title')" = "SSH baseline not applied, SSH left as it was: sshd -t refuses the configuration with the drop-in, so harden removed the drop-in again and did not reload sshd. Find what sshd refuses with sudo sshd -t and run harden again." ]
}

@test "harden keeps a drop-in that is there when key login is not confirmed, and says it is in force" {
  sudo install -D -m 0644 "$STUB/kept.conf" "$DROPIN"
  provision harden
  sudo cmp "$STUB/kept.conf" "$DROPIN"
  ssh_left_alone
  [ "$(finding ssh.baseline_not_applied | jq 'length')" -eq 1 ]
  [[ "$(finding ssh.baseline_not_applied | jq -r '.[0].title')" == *" The drop-in $DROPIN of an earlier run stays in place and in force; harden does not remove it." ]]
}

@test "the preview as root says that a drop-in of an earlier run stays in force" {
  sudo install -D -m 0644 "$STUB/kept.conf" "$DROPIN"
  plan_as_root
  [ "$(jq -r '.[0].action' <<<"$SSH_ENTRY")" = "unchanged" ]
  [[ "$(jq -r '.[0].note' <<<"$SSH_ENTRY")" == *" The drop-in $DROPIN of an earlier run stays in place and in force; harden does not remove it." ]]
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
  # The hook runs as root and gives the key and its directory to the user,
  # so that a check made now would say yes: only the answer at the start
  # keeps the baseline out.
  printf 'install -d -m 0700 -o "%s" -g "%s" "%s" && install -m 0600 -o "%s" -g "%s" "%s" "%s"\n' \
    "$(id -u)" "$(id -g)" "$FAKE_HOME/.ssh" "$(id -u)" "$(id -g)" "$STUB/key.pub" "$KEYS" > "$STUB/sysctl.hook"
  provision harden
  [ -O "$KEYS" ]
  check_as_root
  [ "$status" -eq 0 ]
  [ "$output" = "yes: $USER_NAME can log in over SSH with a key from $KEYS" ]
  [ ! -e "$DROPIN" ]
  ssh_left_alone
  [[ "$(finding ssh.baseline_not_applied | jq -r '.[0].title')" == *"(no: $USER_NAME has no usable public key in $KEYS, ${KEYS}2)."* ]]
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
  [ "$(jq -r '.[0].note' <<<"$SSH_ENTRY")" = "Switches off password login and root login over SSH (PasswordAuthentication no, PermitRootLogin no). Key login as a user other than root must work before applying: on a machine reached over SSH only with a password or only as root, applying ends that access. $SECOND_SESSION_NOTE Checked for this preview: $USER_NAME can log in over SSH with a key from $KEYS." ]
  [ ! -e "$DROPIN" ]
}

@test "the check as root reads and parses the key file with the user's ids: a key file only root can read does not count" {
  give_the_user_a_key
  # ssh-keygen notes the uid it runs with, then does its work.
  local real
  real="$(command -v ssh-keygen)"
  printf '#!/usr/bin/env bash\nid -u >> "%s"\nexec "%s" "$@"\n' "$STUB/ssh-keygen.uids" "$real" > "$STUB/ssh-keygen"
  chmod +x "$STUB/ssh-keygen"
  check_as_root
  [ "$status" -eq 0 ]
  [ "$output" = "yes: $USER_NAME can log in over SSH with a key from $KEYS" ]
  [ "$(sort -u "$STUB/ssh-keygen.uids")" = "$(id -u)" ]
  # The same key, now readable by root only: read as root it would count.
  sudo chown root:root "$KEYS"
  check_as_root
  [ "$status" -eq 1 ]
  [ "$output" = "no: $USER_NAME has no usable public key in $KEYS, ${KEYS}2" ]
}

@test "the check as root asks sshd -T about the file it scans and sees the options the service gives sshd" {
  give_the_user_a_key
  check_as_root
  [ "$status" -eq 0 ]
  grep -qxF "sshd -T -C user=$USER_NAME -f $STUB/sshd_config" "$CALLS"
  # Options in SSHD_OPTS apply on top of sshd_config; sshd -T does not see them.
  printf 'SSHD_OPTS="-o PubkeyAuthentication=no"\n' > "$STUB/default-ssh"
  check_as_root
  [ "$status" -eq 1 ]
  [ "$output" = "cannot tell: SSHD_OPTS in $STUB/default-ssh gives sshd options this check does not see" ]
}

@test "the preview as root takes no SUDO_USER whose name is not a plain user name" {
  # getent knows an account named with a space; its name would go into the
  # plan's lines and into a command printed for the admin.
  cat > "$STUB/getent" <<EOF
#!/usr/bin/env bash
if [ "\$#" -eq 3 ] && [ "\$1" = passwd ] && [ "\$2" = -- ] && [ "\$3" = 'odd name' ]; then
  printf 'odd name:x:%s:%s::%s:/bin/bash\n' "$(id -u)" "$(id -g)" "$FAKE_HOME"
  exit 0
fi
exec /usr/bin/getent "\$@"
EOF
  chmod +x "$STUB/getent"
  give_the_user_a_key
  plan_as_root SUDO_USER='odd name'
  local note
  note="$(jq -r '.[0].note' <<<"$SSH_ENTRY")"
  [[ "$note" == *"key login over SSH as root is not confirmed (cannot tell: the name of the invoking user is not a plain user name)"* ]]
  [[ "$note" != *"odd name"* ]]
}

# kill_session of provision-security.sh, with a warn that prints.
load_kill_session() {
  warn() { echo "warning: $*"; }
  source <(sed -n '/^kill_session() {$/,/^}$/p' "$REPO_ROOT/scripts/provision-security.sh")
  declare -F kill_session >/dev/null
}

@test "kill_session reads the whole stat file: a process name with a newline does not make a process a member" {
  load_kill_session
  # A process outside every session of the check whose name reads like the
  # start of a stat line of session 99999, newline included (a process may
  # name itself, proc(5) /proc/PID/comm).
  bash -c 'printf "x) S 1 1 99999\n" > /proc/self/comm && while :; do sleep 1; done' &
  KEPT_PID=$!
  local i
  for i in $(seq 50); do
    grep -q '^x) S 1 1 99999$' "/proc/$KEPT_PID/comm" && break
    sleep 0.1
  done
  kill_session 99999
  # Still there, and not a zombie (its real state follows the last ") ").
  sleep 0.2
  [ -r "/proc/$KEPT_PID/stat" ]
  run grep -c ') Z ' "/proc/$KEPT_PID/stat"
  [ "$output" = 0 ]
}

@test "kill_session does not count a zombie of the session" {
  load_kill_session
  # A session whose only member has ended: its parent, outside the
  # session, never waits for it (exec sleep), so it stays a zombie.
  bash -c 'setsid sh -c "exit 0" & echo "$!" > "$1"; exec sleep 30' kept "$STUB/zombie.pid" &
  KEPT_PID=$!
  local i zombie=""
  for i in $(seq 50); do
    zombie="$(cat "$STUB/zombie.pid" 2>/dev/null || true)"
    [ -n "$zombie" ] && grep -q ') Z ' "/proc/$zombie/stat" && break
    sleep 0.1
  done
  grep -q ') Z ' "/proc/$zombie/stat"
  run kill_session "$zombie"
  [ "$status" -eq 0 ]
  [[ "$output" != *"were still there"* ]]
}

@test "the check as root takes /home/.ecryptfs/USER for a home that may be locked at the next login" {
  # eCryptfs keeps the encrypted home of USER below /home/.ecryptfs/USER;
  # sshd reads the key file before the session that unlocks it.
  [ ! -e "/home/.ecryptfs/$USER_NAME" ] || skip "/home/.ecryptfs/$USER_NAME is there already"
  if [ -e /home/.ecryptfs ]; then
    ECRYPTFS_MADE="/home/.ecryptfs/$USER_NAME"
  else
    ECRYPTFS_MADE=/home/.ecryptfs
  fi
  sudo mkdir -p "/home/.ecryptfs/$USER_NAME"
  give_the_user_a_key
  check_as_root
  [ "$status" -eq 1 ]
  [ "$output" = "cannot tell: /home/.ecryptfs/$USER_NAME is there: the home of $USER_NAME may be encrypted and readable only while a session is open" ]
}

@test "the check as root reads the SSH unit of the runner itself and finds nothing it cannot see" {
  # The runner's own systemctl and unit, not the stand-in.
  rm -f "$STUB/systemctl"
  if ! grep -qx 'LoadState=loaded' < <(systemctl show -p LoadState ssh.service sshd.service); then
    skip "no SSH unit is loaded on this runner"
  fi
  give_the_user_a_key
  check_as_root
  [ "$status" -eq 0 ]
  [ "$output" = "yes: $USER_NAME can log in over SSH with a key from $KEYS" ]
}

@test "the check as root says the same for a link to a file only root can read as for a link to nothing" {
  install -d -m 0700 "$FAKE_HOME/.ssh"
  sudo install -d -m 0700 -o root -g root "$STUB/root-only"
  sudo install -m 0600 -o root -g root "$STUB/key.pub" "$STUB/root-only/key"
  sudo install -m 0600 -o root -g root "$STUB/key.pub" "$STUB/root-file"
  local target
  for target in "$STUB/root-only/key" "$STUB/root-file" "$STUB/nothing-here"; do
    ln -sfn "$target" "$KEYS"
    check_as_root
    [ "$status" -eq 1 ]
    [ "$output" = "no: $USER_NAME has no usable public key in $KEYS, ${KEYS}2" ]
  done
}

@test "the preview as root ends a check that hangs at its time limit and leaves none of its processes" {
  sshd_T_C_hangs
  plan_as_root LS_SSH_KEY_LOGIN_TIME_LIMIT=3
  [ "$(jq -r '.[0].action' <<<"$SSH_ENTRY")" = "unchanged" ]
  [[ "$(jq -r '.[0].note' <<<"$SSH_ENTRY")" == "Not applied: harden leaves SSH as it is, because key login over SSH as $USER_NAME is not confirmed (cannot tell: check-ssh-key-login.sh did not answer within 3 s)."* ]]
  gone "$STUB/sshd.pid"
}

@test "the preview as root ends a check whose reading of the key files hangs and leaves none of its processes" {
  give_the_user_a_key
  # ssh-keygen runs with the user's ids in a process group of its own
  # timeout: the time limit of provision-security.sh strikes first.
  printf '#!/usr/bin/env bash\necho "$$" > "%s"\nexec sleep 60\n' "$STUB/ssh-keygen.pid" > "$STUB/ssh-keygen"
  chmod +x "$STUB/ssh-keygen"
  plan_as_root LS_SSH_KEY_LOGIN_TIME_LIMIT=3 LS_SSH_KEY_FILES_TIME_LIMIT=60
  [ "$(jq -r '.[0].action' <<<"$SSH_ENTRY")" = "unchanged" ]
  [[ "$(jq -r '.[0].note' <<<"$SSH_ENTRY")" == *"(cannot tell: check-ssh-key-login.sh did not answer within 3 s)."* ]]
  gone "$STUB/ssh-keygen.pid"
}

@test "harden goes on when the check hangs, leaves SSH as it is and none of the check's processes" {
  give_the_user_a_key
  sshd_T_C_hangs
  provision LS_SSH_KEY_LOGIN_TIME_LIMIT=3 harden
  [ ! -e "$DROPIN" ]
  ssh_left_alone
  [[ "$(finding ssh.baseline_not_applied | jq -r '.[0].title')" == "SSH baseline not applied, SSH left as it was: key login over SSH as $USER_NAME is not confirmed (cannot tell: check-ssh-key-login.sh did not answer within 3 s)."* ]]
  gone "$STUB/sshd.pid"
}
