#!/usr/bin/env bats
# harden installs four drop-ins of its own: the Fail2ban jail, the audit
# rules, the sysctl baseline and the SSH baseline. It is to back one of them
# up exactly when the file is there and the step is about to change its
# content, as it does for the other files it backs up
# (backup_config_if_changed in common.sh), so that a repeated harden adds no
# copy of content that is already in place.
# Runs as root on the disposable CI runner with a stubbed PATH; skipped
# everywhere else, because the drop-ins live below /etc.
#
# harden installs the SSH baseline only where the invoking user can log in
# over SSH with a key (scripts/check-ssh-key-login.sh, ssh_key_login.bats).
# So sshd -T prints fixtures/sshd-T-key-login.txt, getent names a home below
# $STUB for the user who runs the tests, and that home gets a key made at
# test time; LS_SSHD_CONFIG names an sshd_config below $STUB; systemctl
# show answers for the SSH unit as openssh-server's ssh.service does
# (ssh_unit_stub.bash).

load ssh_unit_stub

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  BACKUPS="$STUB/backups"
  SAVE="$STUB/saved"
  mkdir -p "$SAVE"
  local cmd
  for cmd in apt apt-get ufw rkhunter chkrootkit lynis sysctl curl gpg aide augenrules; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  write_systemctl_stub "$STUB" "$CALLS"
  cat > "$STUB/sshd" <<EOF
#!/usr/bin/env bash
echo "sshd \$*" >> "$CALLS"
if [ "\$1" = "-T" ]; then
  cat "$BATS_TEST_DIRNAME/fixtures/sshd-T-key-login.txt"
fi
exit 0
EOF
  chmod +x "$STUB/sshd"
  # Key login over SSH for the user who runs the tests, in a home below
  # $STUB, so that harden applies the SSH baseline.
  local user_name fake_home
  user_name="$(id -un)"
  fake_home="$STUB/home"
  mkdir -m 0755 "$fake_home"
  cat > "$STUB/getent" <<EOF
#!/usr/bin/env bash
if [ "\$#" -eq 3 ] && [ "\$1" = passwd ] && [ "\$2" = -- ] && [ "\$3" = "$user_name" ]; then
  printf '%s:x:%s:%s::%s:/bin/bash\n' "$user_name" "$(id -u)" "$(id -g)" "$fake_home"
  exit 0
fi
exec /usr/bin/getent "\$@"
EOF
  chmod +x "$STUB/getent"
  ssh-keygen -q -t ed25519 -N "" -C "drop-in-backups-test" -f "$STUB/key"
  install -d -m 0700 "$fake_home/.ssh"
  install -m 0600 "$STUB/key.pub" "$fake_home/.ssh/authorized_keys"
  printf 'PubkeyAuthentication yes\n' > "$STUB/sshd_config"
  # No venv and no pip install, but the real python3 for the report writers.
  cat > "$STUB/python3" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = "-m" ] && exit 0
exec /usr/bin/python3 "$@"
EOF
  chmod +x "$STUB/python3"
  # tee must pass stdin through: provision logs via exec > >(tee -a LOG)
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"

  # "<speaking name>|<drop-in>|<source in the repository>"
  DROP_INS=(
    "the Fail2ban jail|/etc/fail2ban/jail.d/linux-setup.local|security/config/fail2ban/jail.local"
    "the audit rules|/etc/audit/rules.d/linux-setup.rules|security/config/audit.rules"
    "the sysctl baseline|/etc/sysctl.d/99-linux-setup.conf|security/config/sysctl-hardening.conf"
    "the SSH baseline|/etc/ssh/sshd_config.d/00-linux-setup.conf|security/config/ssh/00-linux-setup.conf"
  )
  local i=0 entry file
  for entry in "${DROP_INS[@]}"; do
    file="$(drop_in_file "$entry")"
    if sudo test -f "$file"; then
      sudo cp -a "$file" "$SAVE/$i"
    fi
    i=$((i + 1))
  done
}

teardown() {
  [ -n "${SAVE:-}" ] || return 0
  local i=0 entry file
  for entry in "${DROP_INS[@]}"; do
    file="$(drop_in_file "$entry")"
    if [ -f "$SAVE/$i" ]; then
      sudo cp -a "$SAVE/$i" "$file"
    else
      sudo rm -f "$file"
    fi
    i=$((i + 1))
  done
  # The backup directory is created by root.
  sudo rm -rf "$STUB"
}

drop_in_name() { printf '%s\n' "${1%%|*}"; }
drop_in_file() { local rest="${1#*|}"; printf '%s\n' "${rest%%|*}"; }
drop_in_source() { printf '%s\n' "$REPO_ROOT/${1##*|}"; }

# Put <text> into every drop-in, root-owned with mode 0644.
plant_all() {
  local entry file
  for entry in "${DROP_INS[@]}"; do
    file="$(drop_in_file "$entry")"
    sudo mkdir -p "$(dirname "$file")"
    printf '%s: %s\n' "$1" "$(drop_in_name "$entry")" | sudo tee "$file" > /dev/null
    sudo chmod 0644 "$file"
  done
}

run_harden() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" \
    LS_SETTINGS_FILE="$STUB/settings.json" LS_SSHD_CONFIG="$STUB/sshd_config" \
    bash "$REPO_ROOT/scripts/provision-security.sh" harden
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
}

# Number of backups of the drop-in <path> (backup_config names them
# <basename>_<date>_<time>, and a second one of the same second
# <basename>_<date>_<time>.1, so each backup counts).
backup_count() {
  sudo bash -c 'ls -1 "$1" 2>/dev/null | grep -c "^${2}_[0-9]" || true' _ "$BACKUPS" "$(basename "$1")"
}

# The content of the newest backup of the drop-in <path>: the names sort by
# their time, and a name with .1 after the time after the one without.
newest_backup_content() {
  sudo bash -c 'newest="$(ls -1 "$1" | grep "^${2}_[0-9]" | sort | tail -n 1)" && [ -n "$newest" ] && cat "$1/$newest"' \
    _ "$BACKUPS" "$(basename "$1")"
}

# Inode and modification time of <path>, nanoseconds included: a rewrite
# changes the time even when it keeps the inode.
file_stamp() {
  sudo stat -c '%i %y' "$1"
}

@test "a first harden backs up each drop-in once, a second right after it adds none" {
  local entry name file
  plant_all "before the first harden"
  run_harden
  for entry in "${DROP_INS[@]}"; do
    name="$(drop_in_name "$entry")"
    file="$(drop_in_file "$entry")"
    echo "first harden: $name"
    [ "$(backup_count "$file")" -eq 1 ]
    [ "$(newest_backup_content "$file")" = "before the first harden: $name" ]
    sudo cmp "$(drop_in_source "$entry")" "$file"
  done
  declare -A stamp
  for entry in "${DROP_INS[@]}"; do
    file="$(drop_in_file "$entry")"
    stamp[$file]="$(file_stamp "$file")"
  done
  # No wait: a backup the second harden took, also within the same second,
  # would have a name of its own and be counted below.
  run_harden
  for entry in "${DROP_INS[@]}"; do
    name="$(drop_in_name "$entry")"
    file="$(drop_in_file "$entry")"
    echo "second harden: $name"
    # The second harden leaves the file as the first one installed it: no
    # new backup, and no rewrite.
    [ "$(backup_count "$file")" -eq 1 ]
    [ "$(newest_backup_content "$file")" = "before the first harden: $name" ]
    [ "$(file_stamp "$file")" = "${stamp[$file]}" ]
    sudo cmp "$(drop_in_source "$entry")" "$file"
  done
}

@test "a drop-in changed between two harden runs gets one new backup with the changed content" {
  local entry name file
  plant_all "before the first harden"
  run_harden
  plant_all "changed between the runs"
  run_harden
  for entry in "${DROP_INS[@]}"; do
    name="$(drop_in_name "$entry")"
    file="$(drop_in_file "$entry")"
    echo "changed between the runs: $name"
    [ "$(backup_count "$file")" -eq 2 ]
    [ "$(newest_backup_content "$file")" = "changed between the runs: $name" ]
    sudo cmp "$(drop_in_source "$entry")" "$file"
  done
}

@test "harden takes no backup of a drop-in that is not there yet" {
  local entry name file
  for entry in "${DROP_INS[@]}"; do
    sudo rm -f "$(drop_in_file "$entry")"
  done
  run_harden
  for entry in "${DROP_INS[@]}"; do
    name="$(drop_in_name "$entry")"
    file="$(drop_in_file "$entry")"
    echo "not there yet: $name"
    [ "$(backup_count "$file")" -eq 0 ]
    sudo cmp "$(drop_in_source "$entry")" "$file"
  done
}
