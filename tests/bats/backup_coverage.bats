#!/usr/bin/env bats
# The files harden and its installers overwrite must be backed up first:
# /etc/apt/apt.conf.d/20auto-upgrades, the files UFW changes
# (/etc/ufw/ufw.conf, /etc/default/ufw, /etc/ufw/user.rules, user6.rules;
# ufw/backend.py files{} and backend_iptables.py _write_rules) and the Falco
# local rules, and the files the system settings harden applies are written
# into (security.env and the timer override). A file that the step leaves as
# it is gets no backup, so a
# repeated harden does not add copies of the same content. The same holds
# for the firewall fix (firewall.disabled), which writes the UFW files as
# harden does, and for install-auditd.sh, which writes the audit rules.
# Runs as root on the disposable CI runner with a stubbed PATH, skipped
# everywhere else, because the files live below /etc. The cases "through
# sudo" run as the runner's user, whose sudo makes them root.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  REAL_SUDO="$(command -v sudo)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  BACKUPS="$STUB/backups"
  SAVE="$STUB/saved"
  mkdir -p "$SAVE"
  local cmd
  for cmd in apt apt-get systemctl rkhunter chkrootkit lynis sshd sysctl curl gpg augenrules; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # sshd -T prints a configuration that names no port, so the rule for SSH
  # is the OpenSSH profile and harden and the firewall fix go on to UFW.
  printf '#!/usr/bin/env bash\necho "sshd $*" >> "%s"\nif [ "$1" = -T ]; then echo "permitrootlogin no"; fi\nexit 0\n' "$CALLS" > "$STUB/sshd"
  # tee must pass stdin through: provision logs via exec > >(tee -a LOG)
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  # For a run as the runner's user: a sudo that makes the command root and
  # keeps the stubs of PATH in front of it.
  mkdir -p "$STUB/user-bin"
  printf '#!/usr/bin/env bash\nexec "%s" env PATH="$PATH" "$@"\n' "$REAL_SUDO" > "$STUB/user-bin/sudo"
  chmod +x "$STUB/user-bin/sudo"
  # ufw changes the files the real one changes: enabling writes ufw.conf,
  # a default policy writes /etc/default/ufw, a rule writes user.rules.
  # user6.rules stays as it is, like a system without IPv6 rules. A rule
  # cannot be added, and nothing is written, while ufw.allow.fails exists.
  # --force only skips a question, before any command.
  cat > "$STUB/ufw" <<EOF
#!/usr/bin/env bash
echo "ufw \$*" >> "$CALLS"
if [ "\$1" = --force ]; then
  shift
fi
case "\$1" in
  allow)
    if [ -f "$STUB/ufw.allow.fails" ]; then
      echo "ERROR: Could not find a profile matching '\$2'" >&2
      exit 1
    fi
    echo "# rule \$2" >> /etc/ufw/user.rules
    ;;
  default) echo "# default \$2 \$3" >> /etc/default/ufw ;;
  enable) echo "ENABLED=yes" >> /etc/ufw/ufw.conf ;;
  status) echo "Status: active" ;;
esac
exit 0
EOF
  chmod +x "$STUB/ufw"

  MANAGED=(
    /etc/apt/apt.conf.d/20auto-upgrades
    /etc/falco/falco_rules.local.yaml
    /etc/ufw/ufw.conf
    /etc/default/ufw
    /etc/ufw/user.rules
    /etc/ufw/user6.rules
    /etc/audit/rules.d/linux-setup.rules
    /etc/systemd/system/security-check.timer.d/override.conf
  )
  local i=0 f
  for f in "${MANAGED[@]}"; do
    if sudo test -f "$f"; then
      sudo cp -a "$f" "$SAVE/$i"
    fi
    i=$((i + 1))
  done
  sudo mkdir -p /etc/apt/apt.conf.d /etc/falco /etc/ufw /etc/default /etc/audit/rules.d \
    /etc/systemd/system/security-check.timer.d
  AUDIT_DIR_MODE=""
  unplant_all
}

teardown() {
  [ -n "${SAVE:-}" ] || return 0
  local i=0 f
  for f in "${MANAGED[@]}"; do
    if [ -f "$SAVE/$i" ]; then
      sudo cp -a "$SAVE/$i" "$f"
    else
      sudo rm -f "$f"
    fi
    i=$((i + 1))
  done
  if [ -n "${AUDIT_DIR_MODE:-}" ]; then
    sudo chmod "$AUDIT_DIR_MODE" /etc/audit
  fi
  # root made the backup directory and, in some cases, files below STUB.
  sudo rm -rf "$BACKUPS"
  sudo rm -rf "$STUB"
}

unplant_all() {
  local f
  for f in "${MANAGED[@]}"; do
    sudo rm -f "$f"
  done
}

plant() {
  printf '%s\n' "$2" | sudo tee "$1" > /dev/null
}

run_harden() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" \
    LS_SETTINGS_FILE="$STUB/settings.json" LS_SECURITY_ENV="$STUB/security.env" \
    bash "$REPO_ROOT/scripts/provision-security.sh" harden
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
}

run_falco_installer() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" \
    bash "$REPO_ROOT/scripts/install-falco.sh"
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
}

# Number of backups of <basename>; the timestamp starts with the year, so
# "ufw" does not count "ufw.conf".
backup_count() {
  sudo bash -c 'ls -1 "$1" 2>/dev/null | grep -c "^$2_[0-9]"' _ "$BACKUPS" "$1" || true
}

# The content of the one backup of <basename>.
backup_content() {
  sudo bash -c 'cat "$1"/"$2"_[0-9]*' _ "$BACKUPS" "$1"
}

# The name of the one backup of <basename>, as rollback.sh --list prints it.
backup_name() {
  sudo bash -c 'cd "$1" && printf "%s\n" "$2"_[0-9]*' _ "$BACKUPS" "$1"
}

# The firewall fix, as the backend starts it; leaves the path of the run's
# JSON in RUN_JSON, taken from the run's own output.
run_fix() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" \
    bash "$REPO_ROOT/scripts/provision-security.sh" fix --fix firewall.disabled
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
  RUN_JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$RUN_JSON" ]
}

run_auditd_installer() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" \
    bash "$REPO_ROOT/scripts/install-auditd.sh"
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
}

# install-auditd.sh as the wiki starts it: as a user other than root, who
# calls sudo for every step that needs root.
run_auditd_installer_as_user() {
  run env PATH="$STUB/user-bin:$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" \
    bash "$REPO_ROOT/scripts/install-auditd.sh"
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
}

# <function> <argument>...: a function of common.sh, called as the runner's
# user with the sudo of user-bin.
common_as_user() {
  run env PATH="$STUB/user-bin:$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" \
    bash -c 'source "$1" && shift && "$@"' _ "$REPO_ROOT/scripts/common.sh" "$@"
}

# Inode and modification time of <path>, nanoseconds included: a rewrite
# changes the time even when it keeps the inode.
file_stamp() {
  sudo stat -c '%i %y' "$1"
}

# /etc/audit as a directory only root may enter (mode 0750 root:root): a
# user other than root cannot even see that the rules file exists.
# teardown puts the mode back.
root_only_audit_dir() {
  AUDIT_DIR_MODE="$(sudo stat -c '%a' /etc/audit)"
  sudo chmod 0750 /etc/audit
}

plant_ufw_files() {
  plant /etc/ufw/ufw.conf 'ENABLED=no'
  plant /etc/default/ufw 'DEFAULT_INPUT_POLICY="ACCEPT"'
  plant /etc/ufw/user.rules '# user rules before'
  plant /etc/ufw/user6.rules '# user6 rules before'
}

# --- 20auto-upgrades ------------------------------------------------------

@test "harden backs up an existing 20auto-upgrades that it changes" {
  plant /etc/apt/apt.conf.d/20auto-upgrades 'APT::Periodic::Unattended-Upgrade "0";'
  run_harden
  [ "$(backup_count 20auto-upgrades)" -eq 1 ]
  [ "$(backup_content 20auto-upgrades)" = 'APT::Periodic::Unattended-Upgrade "0";' ]
  grep -q 'Unattended-Upgrade "1"' /etc/apt/apt.conf.d/20auto-upgrades
}

@test "harden takes no backup of a 20auto-upgrades that already has the content" {
  printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' \
    | sudo tee /etc/apt/apt.conf.d/20auto-upgrades > /dev/null
  run_harden
  [ "$(backup_count 20auto-upgrades)" -eq 0 ]
}

@test "harden takes no backup and no error when 20auto-upgrades does not exist" {
  run_harden
  [ "$(backup_count 20auto-upgrades)" -eq 0 ]
  [ -f /etc/apt/apt.conf.d/20auto-upgrades ]
}

@test "updates.auto=false backs up the file once, with the content from before the run" {
  plant /etc/apt/apt.conf.d/20auto-upgrades 'before-the-run'
  printf '{"updates.auto": false}' > "$STUB/settings.json"
  run_harden
  [ "$(backup_count 20auto-upgrades)" -eq 1 ]
  [ "$(backup_content 20auto-upgrades)" = 'before-the-run' ]
  grep -q 'Unattended-Upgrade "0"' /etc/apt/apt.conf.d/20auto-upgrades
}

# --- security.env and the timer override -----------------------------------
# harden writes the system settings mail.recipient into security.env
# (LS_SECURITY_ENV puts it into the stub directory) and timer.schedule into
# the timer override.

WEEKLY_OVERRIDE='[Timer]
OnCalendar=
OnCalendar=Sun *-*-* 03:00:00'
OTHER_OVERRIDE='[Timer]
OnCalendar=
OnCalendar=Mon *-*-* 01:00:00'

settings_weekly_with_recipient() {
  printf '{"mail.recipient": "new@example.org", "timer.schedule": "weekly-sun-03:00"}' > "$STUB/settings.json"
}

@test "harden backs up security.env and the timer override that it changes, once" {
  settings_weekly_with_recipient
  printf '# own line\nCHKROOTKIT_MAIL_TO="old@example.org"\n' > "$STUB/security.env"
  plant /etc/systemd/system/security-check.timer.d/override.conf "$OTHER_OVERRIDE"
  run_harden
  [ "$(cat "$STUB/security.env")" = "$(printf '# own line\nCHKROOTKIT_MAIL_TO="new@example.org"')" ]
  [ "$(sudo cat /etc/systemd/system/security-check.timer.d/override.conf)" = "$WEEKLY_OVERRIDE" ]
  [ "$(backup_count security.env)" -eq 1 ]
  [ "$(backup_content security.env)" = "$(printf '# own line\nCHKROOTKIT_MAIL_TO="old@example.org"')" ]
  [ "$(backup_count override.conf)" -eq 1 ]
  [ "$(backup_content override.conf)" = "$OTHER_OVERRIDE" ]
  # A second harden finds both as the first one left them.
  run_harden
  [ "$(backup_count security.env)" -eq 1 ]
  [ "$(backup_count override.conf)" -eq 1 ]
}

@test "harden takes no backup of security.env and the timer override that already have the content" {
  settings_weekly_with_recipient
  printf '# own line\nCHKROOTKIT_MAIL_TO="new@example.org"\n' > "$STUB/security.env"
  plant /etc/systemd/system/security-check.timer.d/override.conf "$WEEKLY_OVERRIDE"
  run_harden
  [ "$(backup_count security.env)" -eq 0 ]
  [ "$(backup_count override.conf)" -eq 0 ]
}

@test "harden takes no backup and no error when security.env and the timer override do not exist" {
  settings_weekly_with_recipient
  rm -f "$STUB/security.env"
  run_harden
  [ "$(cat "$STUB/security.env")" = 'CHKROOTKIT_MAIL_TO="new@example.org"' ]
  [ "$(sudo cat /etc/systemd/system/security-check.timer.d/override.conf)" = "$WEEKLY_OVERRIDE" ]
  [ "$(backup_count security.env)" -eq 0 ]
  [ "$(backup_count override.conf)" -eq 0 ]
}

@test "harden with the daily schedule removes the override a weekly schedule wrote, after a backup, and restarts the timer" {
  # As a change of the setting to daily does, so that the timer runs on the
  # schedule settings.json has.
  printf '{"timer.schedule": "daily-07:00"}' > "$STUB/settings.json"
  plant /etc/systemd/system/security-check.timer.d/override.conf "$WEEKLY_OVERRIDE"
  run_harden
  [ ! -e /etc/systemd/system/security-check.timer.d/override.conf ]
  [ "$(backup_count override.conf)" -eq 1 ]
  [ "$(backup_content override.conf)" = "$WEEKLY_OVERRIDE" ]
  # The restart comes once, after the reload that drops the override.
  [ "$(grep -x -B2 'systemctl try-restart security-check.timer' "$CALLS")" = "$(printf '%s\n' \
    'systemctl daemon-reload' \
    'systemctl enable --now security-check.timer' \
    'systemctl try-restart security-check.timer')" ]
  # A second harden finds nothing to remove.
  : > "$CALLS"
  run_harden
  [ "$(backup_count override.conf)" -eq 1 ]
  run grep -c -x 'systemctl try-restart security-check.timer' "$CALLS"
  [ "$output" = 0 ]
}

@test "harden with the daily schedule leaves an override of other content, without a backup" {
  # Not what the weekly schedule writes: an override of the user's own.
  printf '{"timer.schedule": "daily-07:00"}' > "$STUB/settings.json"
  plant /etc/systemd/system/security-check.timer.d/override.conf "$OTHER_OVERRIDE"
  run_harden
  [ "$(sudo cat /etc/systemd/system/security-check.timer.d/override.conf)" = "$OTHER_OVERRIDE" ]
  [ "$(backup_count override.conf)" -eq 0 ]
  run grep -c -x 'systemctl try-restart security-check.timer' "$CALLS"
  [ "$output" = 0 ]
}

@test "harden restarts the timer after it writes a changed weekly override, and not when nothing changed" {
  # As a change of the setting restarts it after writing the override.
  printf '{"timer.schedule": "weekly-sun-03:00"}' > "$STUB/settings.json"
  plant /etc/systemd/system/security-check.timer.d/override.conf "$OTHER_OVERRIDE"
  run_harden
  [ "$(sudo cat /etc/systemd/system/security-check.timer.d/override.conf)" = "$WEEKLY_OVERRIDE" ]
  [ "$(grep -x -B2 'systemctl try-restart security-check.timer' "$CALLS")" = "$(printf '%s\n' \
    'systemctl daemon-reload' \
    'systemctl enable --now security-check.timer' \
    'systemctl try-restart security-check.timer')" ]
  # A second harden finds the override as the first one wrote it.
  : > "$CALLS"
  run_harden
  run grep -c -x 'systemctl try-restart security-check.timer' "$CALLS"
  [ "$output" = 0 ]
}

@test "harden restarts the timer after it writes the weekly override where there was none" {
  printf '{"timer.schedule": "weekly-sun-03:00"}' > "$STUB/settings.json"
  run_harden
  [ "$(sudo cat /etc/systemd/system/security-check.timer.d/override.conf)" = "$WEEKLY_OVERRIDE" ]
  run grep -c -x 'systemctl try-restart security-check.timer' "$CALLS"
  [ "$output" = 1 ]
}

# --- UFW ------------------------------------------------------------------

@test "harden backs up the UFW files that the firewall step changes" {
  plant /etc/ufw/ufw.conf 'ENABLED=no'
  plant /etc/default/ufw 'DEFAULT_INPUT_POLICY="ACCEPT"'
  plant /etc/ufw/user.rules '# user rules before'
  plant /etc/ufw/user6.rules '# user6 rules before'
  run_harden
  grep -q 'ENABLED=yes' /etc/ufw/ufw.conf
  [ "$(backup_count ufw.conf)" -eq 1 ]
  [ "$(backup_content ufw.conf)" = 'ENABLED=no' ]
  [ "$(backup_count ufw)" -eq 1 ]
  [ "$(backup_content ufw)" = 'DEFAULT_INPUT_POLICY="ACCEPT"' ]
  [ "$(backup_count user.rules)" -eq 1 ]
  [ "$(backup_content user.rules)" = '# user rules before' ]
}

@test "harden takes no backup of a UFW file that the firewall step leaves as it is" {
  plant /etc/ufw/user6.rules '# user6 rules before'
  run_harden
  [ "$(backup_count user6.rules)" -eq 0 ]
}

@test "harden takes no backup and no error when the UFW files do not exist" {
  run_harden
  [ "$(backup_count ufw.conf)" -eq 0 ]
  [ "$(backup_count user6.rules)" -eq 0 ]
}

# --- the firewall fix (firewall.disabled) ---------------------------------
# It adds the rule for SSH and enables UFW: ufw writes user.rules and
# ufw.conf. It sets no default policy and no IPv6 rule.

@test "the firewall fix backs up each UFW file it changes once, with the content from before" {
  plant_ufw_files
  run_fix
  [ "$(sudo jq -r '.fix_applied' "$RUN_JSON")" = "true" ]
  sudo grep -q 'ENABLED=yes' /etc/ufw/ufw.conf
  sudo grep -q '# rule OpenSSH' /etc/ufw/user.rules
  [ "$(backup_count ufw.conf)" -eq 1 ]
  [ "$(backup_content ufw.conf)" = 'ENABLED=no' ]
  [ "$(backup_count user.rules)" -eq 1 ]
  [ "$(backup_content user.rules)" = '# user rules before' ]
}

@test "rollback.sh restores what the firewall fix backed up" {
  plant_ufw_files
  run_fix
  local file name
  for file in /etc/ufw/ufw.conf /etc/ufw/user.rules; do
    echo "restore: $file"
    name="$(backup_name "$(basename "$file")")"
    [ -n "$name" ]
    run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" \
      bash "$REPO_ROOT/scripts/rollback.sh" --restore "$name" "$file"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Restored "* ]]
  done
  [ "$(sudo cat /etc/ufw/ufw.conf)" = 'ENABLED=no' ]
  [ "$(sudo cat /etc/ufw/user.rules)" = '# user rules before' ]
}

@test "the firewall fix takes no backup of a UFW file it leaves as it is" {
  plant_ufw_files
  run_fix
  [ "$(sudo cat /etc/default/ufw)" = 'DEFAULT_INPUT_POLICY="ACCEPT"' ]
  [ "$(sudo cat /etc/ufw/user6.rules)" = '# user6 rules before' ]
  [ "$(backup_count ufw)" -eq 0 ]
  [ "$(backup_count user6.rules)" -eq 0 ]
}

@test "the firewall fix takes no backup and no error when the UFW files do not exist" {
  run_fix
  [ "$(sudo jq -r '.fix_applied' "$RUN_JSON")" = "true" ]
  [ "$(sudo jq -r '.fix_error // "none"' "$RUN_JSON")" = "none" ]
  [ "$(backup_count ufw.conf)" -eq 0 ]
  [ "$(backup_count ufw)" -eq 0 ]
  [ "$(backup_count user.rules)" -eq 0 ]
  [ "$(backup_count user6.rules)" -eq 0 ]
}

@test "the firewall fix writes nothing and leaves no backup when the SSH rule cannot be added" {
  touch "$STUB/ufw.allow.fails"
  plant_ufw_files
  run_fix
  [ "$(sudo jq -r '.fix_applied' "$RUN_JSON")" = "false" ]
  run grep '^ufw --force enable' "$CALLS"
  [ "$status" -ne 0 ]
  [ "$(sudo cat /etc/ufw/ufw.conf)" = 'ENABLED=no' ]
  [ "$(sudo cat /etc/default/ufw)" = 'DEFAULT_INPUT_POLICY="ACCEPT"' ]
  [ "$(sudo cat /etc/ufw/user.rules)" = '# user rules before' ]
  [ "$(sudo cat /etc/ufw/user6.rules)" = '# user6 rules before' ]
  [ "$(backup_count ufw.conf)" -eq 0 ]
  [ "$(backup_count ufw)" -eq 0 ]
  [ "$(backup_count user.rules)" -eq 0 ]
  [ "$(backup_count user6.rules)" -eq 0 ]
}

# --- Falco local rules ----------------------------------------------------

@test "install-falco.sh backs up local rules that differ from the repository's" {
  plant /etc/falco/falco_rules.local.yaml '# my own rules'
  run_falco_installer
  cmp "$REPO_ROOT/security/config/falco_rules_local.yaml" /etc/falco/falco_rules.local.yaml
  [ "$(backup_count falco_rules.local.yaml)" -eq 1 ]
  [ "$(backup_content falco_rules.local.yaml)" = '# my own rules' ]
}

@test "install-falco.sh takes no backup of local rules that are the repository's" {
  sudo cp "$REPO_ROOT/security/config/falco_rules_local.yaml" /etc/falco/falco_rules.local.yaml
  run_falco_installer
  [ "$(backup_count falco_rules.local.yaml)" -eq 0 ]
}

@test "install-falco.sh takes no backup and no error when there are no local rules yet" {
  run_falco_installer
  [ "$(backup_count falco_rules.local.yaml)" -eq 0 ]
  [ -f /etc/falco/falco_rules.local.yaml ]
}

# --- aide.conf ------------------------------------------------------------
# LS_AIDE_CONF points the installer at a file in the stub directory.

run_aide_installer() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" \
    LS_AIDE_CONF="$STUB/aide.conf" LS_AIDE_DB="$STUB/aide.db" \
    bash "$REPO_ROOT/scripts/install-aide.sh" --no-baseline
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
}

@test "install-aide.sh backs up an aide.conf that differs from the tuned one" {
  printf '# the distribution conffile\n' > "$STUB/aide.conf"
  run_aide_installer
  cmp "$REPO_ROOT/security/config/aide.conf" "$STUB/aide.conf"
  [ "$(backup_count aide.conf)" -eq 1 ]
  [ "$(backup_content aide.conf)" = '# the distribution conffile' ]
}

@test "install-aide.sh takes no backup of an aide.conf that is the tuned one" {
  cp "$REPO_ROOT/security/config/aide.conf" "$STUB/aide.conf"
  run_aide_installer
  [ "$(backup_count aide.conf)" -eq 0 ]
}

@test "install-aide.sh takes no backup and no error when there is no aide.conf yet" {
  run_aide_installer
  [ "$(backup_count aide.conf)" -eq 0 ]
  cmp "$REPO_ROOT/security/config/aide.conf" "$STUB/aide.conf"
}

# --- install-auditd.sh ----------------------------------------------------

@test "install-auditd.sh backs up audit rules that differ from the repository's, once" {
  plant /etc/audit/rules.d/linux-setup.rules '# my own rules'
  run_auditd_installer
  sudo cmp "$REPO_ROOT/security/config/audit.rules" /etc/audit/rules.d/linux-setup.rules
  [ "$(backup_count linux-setup.rules)" -eq 1 ]
  [ "$(backup_content linux-setup.rules)" = '# my own rules' ]
}

@test "install-auditd.sh leaves audit rules that already have the repository's content untouched" {
  sudo install -m 0640 -o root -g root "$REPO_ROOT/security/config/audit.rules" \
    /etc/audit/rules.d/linux-setup.rules
  local before
  before="$(file_stamp /etc/audit/rules.d/linux-setup.rules)"
  run_auditd_installer
  [ "$(file_stamp /etc/audit/rules.d/linux-setup.rules)" = "$before" ]
  [ "$(backup_count linux-setup.rules)" -eq 0 ]
}

@test "rollback.sh restores what install-auditd.sh backed up and loads it" {
  plant /etc/audit/rules.d/linux-setup.rules '# my own rules'
  run_auditd_installer
  local name
  name="$(backup_name linux-setup.rules)"
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" \
    bash "$REPO_ROOT/scripts/rollback.sh" --restore "$name" /etc/audit/rules.d/linux-setup.rules
  [ "$status" -eq 0 ]
  [[ "$output" == *"Applied: augenrules --load"* ]]
  [ "$(sudo cat /etc/audit/rules.d/linux-setup.rules)" = '# my own rules' ]
}

@test "install-auditd.sh takes no backup and no error when there are no audit rules yet" {
  run_auditd_installer
  sudo cmp "$REPO_ROOT/security/config/audit.rules" /etc/audit/rules.d/linux-setup.rules
  [ "$(backup_count linux-setup.rules)" -eq 0 ]
}

@test "install-auditd.sh run by a user through sudo backs up audit rules only root can see" {
  [ "$(id -u)" -ne 0 ] || skip "needs a user other than root"
  plant /etc/audit/rules.d/linux-setup.rules '# my own rules'
  root_only_audit_dir
  run_auditd_installer_as_user
  sudo cmp "$REPO_ROOT/security/config/audit.rules" /etc/audit/rules.d/linux-setup.rules
  [ "$(backup_count linux-setup.rules)" -eq 1 ]
  [ "$(backup_content linux-setup.rules)" = '# my own rules' ]
}

@test "install-auditd.sh run by a user through sudo adds no backup when nothing changes" {
  [ "$(id -u)" -ne 0 ] || skip "needs a user other than root"
  sudo install -m 0640 -o root -g root "$REPO_ROOT/security/config/audit.rules" \
    /etc/audit/rules.d/linux-setup.rules
  root_only_audit_dir
  run_auditd_installer_as_user
  [ "$(backup_count linux-setup.rules)" -eq 0 ]
}

# --- backup_config_if_changed through sudo --------------------------------
# A user other than root hands the backup to root. The file may lie where
# only root can see it, as the audit rules in /etc/audit do.

@test "backup_config_if_changed through sudo backs up a changed file only root can see" {
  [ "$(id -u)" -ne 0 ] || skip "needs a user other than root"
  sudo install -d -m 0750 -o root -g root "$STUB/root-only"
  printf 'old\n' | sudo tee "$STUB/root-only/linux-setup.rules" > /dev/null
  printf 'new\n' > "$STUB/new.rules"
  common_as_user backup_config_if_changed "$STUB/root-only/linux-setup.rules" "$STUB/new.rules"
  [ "$status" -eq 0 ]
  [ "$(backup_count linux-setup.rules)" -eq 1 ]
  [ "$(backup_content linux-setup.rules)" = 'old' ]
}

@test "backup_config_if_changed through sudo takes no backup of an unchanged file only root can see" {
  [ "$(id -u)" -ne 0 ] || skip "needs a user other than root"
  sudo install -d -m 0750 -o root -g root "$STUB/root-only"
  printf 'same\n' | sudo tee "$STUB/root-only/linux-setup.rules" > /dev/null
  printf 'same\n' > "$STUB/new.rules"
  common_as_user backup_config_if_changed "$STUB/root-only/linux-setup.rules" "$STUB/new.rules"
  [ "$status" -eq 0 ]
  [ "$(backup_count linux-setup.rules)" -eq 0 ]
}

# --- install-ufw.sh and install-firewall.sh -------------------------------
# Both run ufw, which writes the UFW files itself. install-ufw.sh changes
# the firewall only with UFW_ENABLE=true. It runs from scripts/ (it sources
# ./init_scripts.sh) as a user other than root and calls sudo itself, as
# the TUI starts it; dpkg answers that ufw is installed, so it installs
# nothing. install-firewall.sh runs as root, as firewall_installer.bats
# starts it.

# <VAR=value>...: install-ufw.sh as the runner's user with these variables.
run_ufw_installer_as_user() {
  mkdir -p "$STUB/ufw-installer-bin"
  printf '#!/usr/bin/env bash\necho "dpkg $*" >> "%s"\nexit 0\n' "$CALLS" > "$STUB/ufw-installer-bin/dpkg"
  chmod +x "$STUB/ufw-installer-bin/dpkg"
  run env PATH="$STUB/user-bin:$STUB/ufw-installer-bin:$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" "$@" \
    bash -c 'cd "$1" && bash ./install-ufw.sh' _ "$REPO_ROOT/scripts"
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
}

run_firewall_installer() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" \
    bash "$REPO_ROOT/scripts/install-firewall.sh"
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
}

@test "install-ufw.sh run by a user backs up each UFW file it changes once, with the content from before" {
  [ "$(id -u)" -ne 0 ] || skip "needs a user other than root"
  plant_ufw_files
  run_ufw_installer_as_user UFW_ENABLE=true UFW_ALLOW_SSH=true
  sudo grep -q 'ENABLED=yes' /etc/ufw/ufw.conf
  sudo grep -q '^# default' /etc/default/ufw
  sudo grep -q '# rule OpenSSH' /etc/ufw/user.rules
  [ "$(backup_count ufw.conf)" -eq 1 ]
  [ "$(backup_content ufw.conf)" = 'ENABLED=no' ]
  [ "$(backup_count ufw)" -eq 1 ]
  [ "$(backup_content ufw)" = 'DEFAULT_INPUT_POLICY="ACCEPT"' ]
  [ "$(backup_count user.rules)" -eq 1 ]
  [ "$(backup_content user.rules)" = '# user rules before' ]
  # user6.rules was left as it was: its backup is dropped again.
  [ "$(backup_count user6.rules)" -eq 0 ]
}

@test "install-ufw.sh without UFW_ENABLE runs no ufw and takes no backup" {
  [ "$(id -u)" -ne 0 ] || skip "needs a user other than root"
  plant_ufw_files
  run_ufw_installer_as_user
  run grep '^ufw ' "$CALLS"
  [ "$status" -ne 0 ]
  [ "$(sudo cat /etc/ufw/ufw.conf)" = 'ENABLED=no' ]
  [ "$(backup_count ufw.conf)" -eq 0 ]
  [ "$(backup_count user.rules)" -eq 0 ]
}

@test "install-ufw.sh takes no backup and no error when the UFW files do not exist" {
  [ "$(id -u)" -ne 0 ] || skip "needs a user other than root"
  run_ufw_installer_as_user UFW_ENABLE=true UFW_ALLOW_SSH=true
  [ "$(backup_count ufw.conf)" -eq 0 ]
  [ "$(backup_count ufw)" -eq 0 ]
  [ "$(backup_count user.rules)" -eq 0 ]
  [ "$(backup_count user6.rules)" -eq 0 ]
}

@test "install-firewall.sh backs up each UFW file it changes once, with the content from before" {
  plant_ufw_files
  run_firewall_installer
  sudo grep -q 'ENABLED=yes' /etc/ufw/ufw.conf
  sudo grep -q '^# default deny incoming' /etc/default/ufw
  sudo grep -q '# rule 22/tcp' /etc/ufw/user.rules
  [ "$(backup_count ufw.conf)" -eq 1 ]
  [ "$(backup_content ufw.conf)" = 'ENABLED=no' ]
  [ "$(backup_count ufw)" -eq 1 ]
  [ "$(backup_content ufw)" = 'DEFAULT_INPUT_POLICY="ACCEPT"' ]
  [ "$(backup_count user.rules)" -eq 1 ]
  [ "$(backup_content user.rules)" = '# user rules before' ]
  [ "$(backup_count user6.rules)" -eq 0 ]
}

@test "install-firewall.sh run by a user through sudo backs up the UFW files it changes" {
  [ "$(id -u)" -ne 0 ] || skip "needs a user other than root"
  plant_ufw_files
  run env PATH="$STUB/user-bin:$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" \
    bash "$REPO_ROOT/scripts/install-firewall.sh"
  printf '%s\n' "$output"
  [ "$status" -eq 0 ]
  [ "$(backup_count ufw.conf)" -eq 1 ]
  [ "$(backup_content ufw.conf)" = 'ENABLED=no' ]
  [ "$(backup_count user.rules)" -eq 1 ]
  [ "$(backup_count user6.rules)" -eq 0 ]
}

@test "install-firewall.sh takes no backup and no error when the UFW files do not exist" {
  run_firewall_installer
  [ "$(backup_count ufw.conf)" -eq 0 ]
  [ "$(backup_count ufw)" -eq 0 ]
  [ "$(backup_count user.rules)" -eq 0 ]
  [ "$(backup_count user6.rules)" -eq 0 ]
}
