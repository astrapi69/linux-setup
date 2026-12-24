#!/usr/bin/env bats
# A repeated harden that has nothing to change writes nothing (issue #151).
# A file, directory or firewall setting that is already as harden would
# make it stays untouched, its status change time included: that is the
# time find -cnewer and AIDE read, and chown and chmod move it even when
# owner and mode stay the same (POSIX.1-2017, chown() and chmod()). What
# the checkout changed is installed again, and backed up once where harden
# backs it up.
# The SSH baseline drop-in is left out here: its step is changed elsewhere.
# Runs as root on the disposable CI runner with a stubbed PATH; skipped
# everywhere else, because harden installs below /etc and /usr/local/lib.

LS_BASE=/usr/local/lib/linux-setup

# Every file harden installs below the trees aide.conf watches, but the SSH
# baseline drop-in. Each is checked with its directory: a file written
# anew under the same name changes the directory as well.
INSTALLED_FILES=(
  /etc/apt/apt.conf.d/20auto-upgrades
  /etc/default/linux-setup
  /etc/fail2ban/jail.d/linux-setup.local
  /etc/audit/rules.d/linux-setup.rules
  /etc/sysctl.d/99-linux-setup.conf
  /etc/falco/falco_rules.local.yaml
  /etc/aide/aide.conf
  /etc/systemd/system/aide-check.service
  /etc/systemd/system/aide-check.timer
  /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
  /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf
  /etc/systemd/system/linux-setupd.service
  /etc/systemd/system/security-check.service
  /etc/systemd/system/security-check.timer
  /etc/logrotate.d/linux-setup
)

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  BACKUPS="$STUB/backups"
  local cmd
  for cmd in apt apt-get systemctl rkhunter chkrootkit lynis sysctl curl gpg aide augenrules; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # sshd -T prints a configuration that names no port, so the rule for SSH
  # is the OpenSSH profile and harden goes on to UFW.
  printf '#!/usr/bin/env bash\necho "sshd $*" >> "%s"\nif [ "$1" = -T ]; then echo "permitrootlogin no"; fi\nexit 0\n' "$CALLS" > "$STUB/sshd"
  chmod +x "$STUB/sshd"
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
  # Stand-ins for the baseline check and the process check: they log their
  # call and report no findings, in the shape of the real scripts.
  local check
  for check in verify-baseline verify-processes; do
    cat > "$STUB/$check.sh" <<EOF
#!/usr/bin/env bash
echo "$check \$*" >> "$CALLS"
out=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in --json-out) out="\$2"; shift 2 ;; *) shift ;; esac
done
printf '{"findings":[]}\n' > "\$out"
exit 0
EOF
    chmod +x "$STUB/$check.sh"
  done
  # ufw, as ufw(8) answers where it matters: "status" says whether the
  # firewall is loaded, "status verbose" adds the default policies while it
  # is (ufw.defaults holds them), "--force enable" loads it and sets ENABLED
  # in ufw.conf, and "default <policy> <direction>" sets the policy of that
  # direction.
  cat > "$STUB/ufw" <<'EOF'
#!/usr/bin/env bash
dir="$(dirname "$0")"
echo "ufw $*" >> "$dir/calls.log"
case "$1" in
  --force)
    if [ "$2" = "enable" ]; then
      touch "$dir/ufw.active"
      printf 'ENABLED=yes\n' > "$dir/ufw.conf"
    fi
    ;;
  default)
    sed -i -E "s/[a-z]+ \($3\)/$2 ($3)/" "$dir/ufw.defaults"
    ;;
  status)
    if [ -f "$dir/ufw.active" ]; then
      echo "Status: active"
      if [ "${2:-}" = "verbose" ]; then
        echo "Logging: on (low)"
        echo "Default: $(cat "$dir/ufw.defaults")"
        echo "New profiles: skip"
      fi
    else
      echo "Status: inactive"
    fi
    ;;
esac
exit 0
EOF
  chmod +x "$STUB/ufw"
  printf 'deny (incoming), allow (outgoing), disabled (routed)\n' > "$STUB/ufw.defaults"
  printf 'ENABLED=no\n' > "$STUB/ufw.conf"
  # A tree left by another test file would hide what the first harden of a
  # test installs.
  sudo rm -rf "$LS_BASE"
  # The weekly schedule writes its override where systemd reads it; what
  # was there is put back after the test. security.env goes into the temp
  # directory (LS_SECURITY_ENV).
  OVERRIDE=/etc/systemd/system/security-check.timer.d/override.conf
  OVERRIDE_DIR_NEW=""
  sudo test -d "${OVERRIDE%/*}" || OVERRIDE_DIR_NEW=yes
  if sudo test -f "$OVERRIDE"; then
    sudo cp -a "$OVERRIDE" "$STUB/override.saved"
  fi
  SEC_ENV="$STUB/linux-setup/security.env"
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  if [ -f "$STUB/override.saved" ]; then
    sudo cp -a "$STUB/override.saved" "$OVERRIDE"
  else
    sudo rm -f "$OVERRIDE"
  fi
  if [ -n "$OVERRIDE_DIR_NEW" ]; then
    sudo rmdir "${OVERRIDE%/*}" 2>/dev/null || true
  fi
  sudo rm -f /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
  sudo rm -f /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf
  sudo rm -f /etc/systemd/system/linux-setupd.service
  sudo rm -rf "$LS_BASE"
  # The backup directory is created by root.
  sudo rm -rf "$STUB"
}

# harden with the stubs, started from the tree <root> (the checkout when
# none is given).
run_harden() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" \
    LS_SETTINGS_FILE="$STUB/settings.json" LS_SECURITY_ENV="$SEC_ENV" LS_UFW_CONF="$STUB/ufw.conf" \
    LS_VERIFY_BASELINE="$STUB/verify-baseline.sh" LS_VERIFY_PROCESSES="$STUB/verify-processes.sh" \
    bash "${1:-$REPO_ROOT}/scripts/provision-security.sh" harden
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
}

# The number of calls that match the pattern $1.
calls() {
  grep -c -E "$1" "$CALLS" || true
}

# Every file and directory harden installs, and the installed tree, whose
# status changed after the file <mark> was made; one path per line.
changed_since() {
  local f
  {
    for f in "${INSTALLED_FILES[@]}"; do
      sudo find "$f" "$(dirname "$f")" -maxdepth 0 -cnewer "$1"
    done
    sudo find "$LS_BASE" -cnewer "$1"
  } | sort -u
}

# Number of backups of the file named <basename> (backup_config names them
# <basename>_<date>_<time>).
backup_count() {
  sudo bash -c 'ls -1 "$1" 2>/dev/null | grep -c "^${2}_[0-9]" || true' _ "$BACKUPS" "$1"
}

# The content of the newest backup of the file named <basename>.
newest_backup_content() {
  sudo bash -c 'newest="$(ls -1 "$1" | grep "^${2}_[0-9]" | sort | tail -n 1)" && [ -n "$newest" ] && cat "$1/$newest"' \
    _ "$BACKUPS" "$1"
}

# The files of the tree <dir> as paths relative to it, without byte-code
# caches, sorted.
tree_files() {
  (cd "$1" && find . -name __pycache__ -prune -o -type f -print | sed 's|^\./||' | sort)
}

@test "a second harden right after the first changes the status of nothing it installs, and adds no backup" {
  run_harden
  local f
  for f in "${INSTALLED_FILES[@]}"; do
    sudo test -f "$f"
  done
  [ -f "$LS_BASE/scripts/provision-security.sh" ]
  local mark="$STUB/mark" backups_before
  touch "$mark"
  backups_before="$(sudo find "$BACKUPS" -type f | wc -l)"
  # A change in the same tick of the clock as the mark would not count as
  # newer.
  sleep 1
  run_harden
  local changed
  changed="$(changed_since "$mark")"
  echo "changed by the second harden:"
  echo "$changed"
  [ -z "$changed" ]
  [ "$(sudo find "$BACKUPS" -type f | wc -l)" -eq "$backups_before" ]
}

@test "a file harden installs, changed between two runs, is installed again and backed up once where harden backs it up" {
  run_harden
  local auto_upgrades="$STUB/20auto-upgrades"
  printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > "$auto_upgrades"
  # "<file>|<what it holds after harden>|<backed up: yes or no>"
  local entries=(
    "/etc/apt/apt.conf.d/20auto-upgrades|$auto_upgrades|yes"
    "/etc/aide/aide.conf|$REPO_ROOT/security/config/aide.conf|yes"
    "/etc/falco/falco_rules.local.yaml|$REPO_ROOT/security/config/falco_rules_local.yaml|yes"
    "/etc/systemd/system/security-check.timer|$REPO_ROOT/security/systemd/security-check.timer|no"
    "/usr/share/polkit-1/actions/org.astrapi.linux-setup.policy|$REPO_ROOT/packaging/polkit/org.astrapi.linux-setup.policy|no"
    "$LS_BASE/scripts/check-aide.sh|$REPO_ROOT/scripts/check-aide.sh|no"
    "$LS_BASE/security/config/sysctl-hardening.conf|$REPO_ROOT/security/config/sysctl-hardening.conf|no"
  )
  local entry file source backed before
  declare -A count
  for entry in "${entries[@]}"; do
    IFS='|' read -r file source backed <<< "$entry"
    count[$file]="$(backup_count "$(basename "$file")")"
    printf 'changed between the runs: %s\n' "$file" | sudo tee "$file" > /dev/null
  done
  # The same content as harden installs it, but the wrong mode.
  sudo chmod 0600 /etc/systemd/system/aide-check.service
  sleep 1
  run_harden
  for entry in "${entries[@]}"; do
    IFS='|' read -r file source backed <<< "$entry"
    echo "changed between the runs: $file"
    sudo cmp "$source" "$file"
    before="${count[$file]}"
    if [ "$backed" = yes ]; then
      [ "$(backup_count "$(basename "$file")")" -eq $((before + 1)) ]
      [ "$(newest_backup_content "$(basename "$file")")" = "changed between the runs: $file" ]
    else
      [ "$(backup_count "$(basename "$file")")" -eq "$before" ]
    fi
  done
  [ "$(sudo stat -c '%a %U %G' /etc/systemd/system/aide-check.service)" = "644 root root" ]
  sudo cmp "$REPO_ROOT/security/systemd/aide-check.service" /etc/systemd/system/aide-check.service
}

@test "harden removes from the installed scripts, security and packaging trees what the checkout no longer has" {
  run_harden
  sudo touch "$LS_BASE/scripts/retired-installer.sh" "$LS_BASE/security/config/retired.conf" \
    "$LS_BASE/packaging/retired.txt"
  sudo mkdir -p "$LS_BASE/security/retired-dir"
  sudo touch "$LS_BASE/security/retired-dir/file"
  run_harden
  [ ! -e "$LS_BASE/scripts/retired-installer.sh" ]
  [ ! -e "$LS_BASE/security/config/retired.conf" ]
  [ ! -e "$LS_BASE/packaging/retired.txt" ]
  [ ! -e "$LS_BASE/security/retired-dir" ]
  local tree
  for tree in scripts security packaging; do
    echo "tree: $tree"
    [ "$(tree_files "$LS_BASE/$tree")" = "$(tree_files "$REPO_ROOT/$tree")" ]
  done
}

@test "the installed trees are root-owned, directories and scripts 0755, common.sh and every other file 0644" {
  run_harden
  local wrong
  wrong="$(find "$LS_BASE/scripts" "$LS_BASE/security" "$LS_BASE/packaging" "$LS_BASE/etc" \
    -printf '%y %m %u:%g %p\n' | awk -v scripts="$LS_BASE/scripts/" '
      { want = "644" }
      $1 == "d" { want = "755" }
      $1 == "f" && index($4, scripts) == 1 && $4 ~ /\.sh$/ && $4 !~ /\/common\.sh$/ { want = "755" }
      $2 != want || $3 != "root:root" { print }')"
  echo "not as installed: $wrong"
  [ -z "$wrong" ]
  [ "$(stat -c '%a' "$LS_BASE/scripts/provision-security.sh")" = "755" ]
  [ "$(stat -c '%a' "$LS_BASE/scripts/common.sh")" = "644" ]
}

@test "a harden started from the installed tree deletes nothing in it" {
  run_harden
  sudo touch "$LS_BASE/scripts/retired-installer.sh" "$LS_BASE/security/config/retired.conf" \
    "$LS_BASE/packaging/retired.txt"
  run_harden "$LS_BASE"
  [ -e "$LS_BASE/scripts/retired-installer.sh" ]
  [ -e "$LS_BASE/security/config/retired.conf" ]
  [ -e "$LS_BASE/packaging/retired.txt" ]
}

# --- UFW: a step whose effect ufw reports is not taken again

# UFW as a harden of the desktop profile leaves it: active, starting at
# boot, incoming denied and outgoing allowed.
ufw_as_hardened() {
  touch "$STUB/ufw.active"
  printf 'deny (incoming), allow (outgoing), deny (routed)\n' > "$STUB/ufw.defaults"
  printf 'ENABLED=yes\n' > "$STUB/ufw.conf"
}

@test "a harden on a UFW that is active, starts at boot and has the profile's defaults neither enables it nor sets a default" {
  ufw_as_hardened
  run_harden
  [ "$(calls '^ufw --force enable')" -eq 0 ]
  [ "$(calls '^ufw default ')" -eq 0 ]
  # The rule for SSH is still asked for: ufw skips a rule it has itself.
  [ "$(calls '^ufw allow OpenSSH$')" -eq 1 ]
  [[ "$output" == *"ufw --force enable skipped: UFW is active"* ]]
  [[ "$output" == *"ufw default deny incoming skipped"* ]]
  [[ "$output" == *"ufw default allow outgoing skipped"* ]]
}

@test "a harden on an active UFW that does not start at boot enables it" {
  ufw_as_hardened
  printf 'ENABLED=no\n' > "$STUB/ufw.conf"
  run_harden
  [ "$(calls '^ufw --force enable$')" -eq 1 ]
}

@test "a harden sets only the default policy that UFW does not report" {
  ufw_as_hardened
  printf 'allow (incoming), allow (outgoing), deny (routed)\n' > "$STUB/ufw.defaults"
  run_harden
  [ "$(calls '^ufw default deny incoming$')" -eq 1 ]
  [ "$(calls '^ufw default ')" -eq 1 ]
  grep -q '^deny (incoming), allow (outgoing)' "$STUB/ufw.defaults"
}

@test "a harden on an inactive UFW enables it, then sets the defaults it does not report" {
  printf 'allow (incoming), allow (outgoing), deny (routed)\n' > "$STUB/ufw.defaults"
  run_harden
  [ "$(calls '^ufw --force enable$')" -eq 1 ]
  [ "$(calls '^ufw default deny incoming$')" -eq 1 ]
  [ "$(calls '^ufw default ')" -eq 1 ]
}

# --- System settings that are set: the timer override and security.env

# Inode, modification and status change time of <path>.
stamp() {
  sudo stat -c '%i %y %z' "$1"
}

@test "a second harden with the weekly schedule and a mail recipient writes neither the timer override nor security.env again, nor their directories" {
  printf '{"timer.schedule": "weekly-sun-03:00", "mail.recipient": "admin@example.org"}\n' > "$STUB/settings.json"
  run_harden
  sudo grep -qxF 'OnCalendar=Sun *-*-* 03:00:00' "$OVERRIDE"
  sudo grep -qF 'admin@example.org' "$SEC_ENV"
  local path before=() backups_before i=0
  local paths=("$OVERRIDE" "${OVERRIDE%/*}" "$SEC_ENV" "${SEC_ENV%/*}")
  for path in "${paths[@]}"; do
    before+=("$(stamp "$path")")
  done
  backups_before="$(sudo find "$BACKUPS" -type f | wc -l)"
  : > "$CALLS"
  sleep 1
  run_harden
  for path in "${paths[@]}"; do
    echo "written again: $path"
    [ "$(stamp "$path")" = "${before[$i]}" ]
    i=$((i + 1))
  done
  [ "$(sudo find "$BACKUPS" -type f | wc -l)" -eq "$backups_before" ]
  # The timer is restarted only when the override changed.
  [ "$(calls '^systemctl try-restart security-check\.timer$')" -eq 0 ]
}

@test "a harden with the weekly schedule writes an override of other content and security.env without the address, after a backup each" {
  printf '{"timer.schedule": "weekly-sun-03:00", "mail.recipient": "admin@example.org"}\n' > "$STUB/settings.json"
  run_harden
  printf '[Timer]\nOnCalendar=daily\n' | sudo tee "$OVERRIDE" > /dev/null
  printf 'CHKROOTKIT_MAIL_TO=""\n' | sudo tee "$SEC_ENV" > /dev/null
  local override_backups env_backups
  override_backups="$(backup_count override.conf)"
  env_backups="$(backup_count security.env)"
  : > "$CALLS"
  run_harden
  sudo grep -qxF 'OnCalendar=Sun *-*-* 03:00:00' "$OVERRIDE"
  sudo grep -qF 'admin@example.org' "$SEC_ENV"
  [ "$(backup_count override.conf)" -eq $((override_backups + 1)) ]
  [ "$(backup_count security.env)" -eq $((env_backups + 1)) ]
  [ "$(calls '^systemctl try-restart security-check\.timer$')" -eq 1 ]
}
