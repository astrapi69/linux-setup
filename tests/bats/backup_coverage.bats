#!/usr/bin/env bats
# The files harden and its installers overwrite must be backed up first:
# /etc/apt/apt.conf.d/20auto-upgrades, the files UFW changes
# (/etc/ufw/ufw.conf, /etc/default/ufw, /etc/ufw/user.rules, user6.rules;
# ufw/backend.py files{} and backend_iptables.py _write_rules) and the Falco
# local rules. A file that the step leaves as it is gets no backup, so a
# repeated harden does not add copies of the same content.
# Runs as root on the disposable CI runner with a stubbed PATH, skipped
# everywhere else, because the files live below /etc.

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
  for cmd in apt apt-get systemctl rkhunter chkrootkit lynis sshd sysctl curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # tee must pass stdin through: provision logs via exec > >(tee -a LOG)
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  # ufw changes the files the real one changes: enabling writes ufw.conf,
  # a default policy writes /etc/default/ufw, a rule writes user.rules.
  # user6.rules stays as it is, like a system without IPv6 rules.
  cat > "$STUB/ufw" <<EOF
#!/usr/bin/env bash
echo "ufw \$*" >> "$CALLS"
case "\$1" in
  allow) echo "# rule \$2" >> /etc/ufw/user.rules ;;
  default) echo "# default \$2 \$3" >> /etc/default/ufw ;;
  --force) echo "ENABLED=yes" >> /etc/ufw/ufw.conf ;;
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
  )
  local i=0 f
  for f in "${MANAGED[@]}"; do
    if sudo test -f "$f"; then
      sudo cp -a "$f" "$SAVE/$i"
    fi
    i=$((i + 1))
  done
  sudo mkdir -p /etc/apt/apt.conf.d /etc/falco /etc/ufw /etc/default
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
  sudo rm -rf "$BACKUPS"
  rm -rf "$STUB"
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
    LS_SETTINGS_FILE="$STUB/settings.json" \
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
