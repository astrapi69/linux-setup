#!/usr/bin/env bats
# A Fail2ban that runs keeps the jails it read when it started. harden
# installs the jail drop-in /etc/fail2ban/jail.d/linux-setup.local and later
# runs `systemctl enable --now auditd fail2ban apparmor`, which starts a
# Fail2ban that is not running and leaves a running one as it is. So a
# jail that harden changed is in effect in a running Fail2ban only after a
# reload: the unit's ExecReload= is `fail2ban-client reload`, which reloads
# the configuration without restarting the server (fail2ban-client(1)).
# A run that leaves the jail as it is reloads nothing.
# Runs as root on the disposable CI runner with a stubbed PATH; skipped
# everywhere else, because the jail lives below /etc.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  BACKUPS="$STUB/backups"
  JAIL=/etc/fail2ban/jail.d/linux-setup.local
  JAIL_SOURCE="$REPO_ROOT/security/config/fail2ban/jail.local"
  local cmd
  for cmd in apt apt-get ufw rkhunter chkrootkit lynis sshd sysctl curl gpg aide augenrules; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # systemctl: Fail2ban is active unless fail2ban.inactive exists. A reload
  # of it fails while fail2ban.reload.fails exists; each reload keeps the
  # jail as it was at that moment in jail-at-reload.
  cat > "$STUB/systemctl" <<EOF
#!/usr/bin/env bash
echo "systemctl \$*" >> "$CALLS"
names_fail2ban=false
for a in "\$@"; do
  case "\$a" in fail2ban | fail2ban.service) names_fail2ban=true ;; esac
done
case "\$1" in
  is-active)
    if [ "\$names_fail2ban" = true ] && [ -f "$STUB/fail2ban.inactive" ]; then
      exit 3
    fi
    ;;
  reload)
    if [ "\$names_fail2ban" = true ]; then
      cp "$JAIL" "$STUB/jail-at-reload"
      if [ -f "$STUB/fail2ban.reload.fails" ]; then
        echo "Job for fail2ban.service failed." >&2
        exit 1
      fi
    fi
    ;;
esac
exit 0
EOF
  chmod +x "$STUB/systemctl"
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

  if sudo test -f "$JAIL"; then
    sudo cp -a "$JAIL" "$STUB/jail-saved"
  fi
  sudo mkdir -p "$(dirname "$JAIL")"
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  if [ -f "$STUB/jail-saved" ]; then
    sudo cp -a "$STUB/jail-saved" "$JAIL"
  else
    sudo rm -f "$JAIL"
  fi
  # The backup directory is created by root.
  sudo rm -rf "$STUB"
}

# A jail with other content than the repository's, root-owned, mode 0644.
plant_other_jail() {
  printf '# a jail harden did not write\n' | sudo tee "$JAIL" > /dev/null
  sudo chmod 0644 "$JAIL"
}

# The jail exactly as harden installs it.
plant_repository_jail() {
  sudo install -m 0644 -o root -g root "$JAIL_SOURCE" "$JAIL"
}

# Runs harden and leaves the path of that run's JSON in RUN_JSON, taken
# from the run's own output.
run_harden() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" \
    LS_SETTINGS_FILE="$STUB/settings.json" \
    bash "$REPO_ROOT/scripts/provision-security.sh" harden
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
  RUN_JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$RUN_JSON" ]
}

# How often the run reloaded Fail2ban.
reloads() {
  grep -c -E '^systemctl reload (fail2ban|fail2ban\.service)$' "$CALLS" || true
}

# The findings of this run with the id <id>, as a JSON array.
finding() {
  sudo jq -c --arg id "$1" '[.findings // [] | .[] | select(.id == $id)]' "$RUN_JSON"
}

@test "harden does not reload a running Fail2ban after it changed the jail" {
  plant_other_jail
  run_harden
  sudo cmp "$JAIL_SOURCE" "$JAIL"
  [ "$(reloads)" -eq 0 ]
}

@test "harden does not reload a running Fail2ban after it installed a jail that was not there" {
  sudo rm -f "$JAIL"
  run_harden
  sudo cmp "$JAIL_SOURCE" "$JAIL"
  [ "$(reloads)" -eq 0 ]
}

@test "harden reloads nothing when the jail is already in place" {
  plant_repository_jail
  run_harden
  [ "$(reloads)" -eq 0 ]
}

@test "harden starts a Fail2ban that is not running and reloads nothing" {
  touch "$STUB/fail2ban.inactive"
  plant_other_jail
  run_harden
  sudo cmp "$JAIL_SOURCE" "$JAIL"
  [ "$(reloads)" -eq 0 ]
  grep -q '^systemctl enable --now auditd fail2ban apparmor$' "$CALLS"
}

@test "harden reports no reload problem while it reloads nothing" {
  touch "$STUB/fail2ban.reload.fails"
  plant_other_jail
  run_harden
  [ "$(finding fail2ban.jail_not_reloaded | jq 'length')" -eq 0 ]
}
