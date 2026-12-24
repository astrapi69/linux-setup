#!/usr/bin/env bats
# harden installs the sysctl baseline as /etc/sysctl.d/99-linux-setup.conf
# and loads it with `sysctl --system`; when it aligned UFW's own sysctl file
# with the baseline, it loads it once more after the firewall step. sysctl
# of procps-ng ends with 1 when it cannot write a value it read, an unknown
# key aside (src/sysctl.c: --system sets IgnoreError, which passes over
# ENOENT only), for example on a read-only /proc/sys or with a value the
# kernel refuses. The kernel then does not run with the baseline, and the
# run says so: a warning and the finding sysctl.baseline_not_applied.
#
# Runs as root on the disposable CI runner with a stubbed PATH; skipped
# everywhere else, because harden writes below /etc. `sysctl --system`
# fails while sysctl.fails exists.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  BACKUPS="$STUB/backups"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sshd curl gpg aide augenrules; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  cat > "$STUB/sysctl" <<EOF
#!/usr/bin/env bash
echo "sysctl \$*" >> "$CALLS"
if [ "\$1" = --system ] && [ -f "$STUB/sysctl.fails" ]; then
  echo 'sysctl: setting key "kernel.dmesg_restrict": Read-only file system' >&2
  exit 1
fi
exit 0
EOF
  chmod +x "$STUB/sysctl"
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
  # UFW's own sysctl file: none, unless a case writes one.
  UFW_SYSCTL="$STUB/ufw-sysctl.conf"
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  # The backup directory is created by root.
  sudo rm -rf "$STUB"
}

# Runs harden and leaves the path of that run's JSON in RUN_JSON, taken
# from the run's own output.
run_harden() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" \
    LS_SETTINGS_FILE="$STUB/settings.json" LS_UFW_SYSCTL_CONF="$UFW_SYSCTL" \
    bash "$REPO_ROOT/scripts/provision-security.sh" harden
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
  RUN_JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$RUN_JSON" ]
}

# How often the run loaded the sysctl files.
system_loads() {
  grep -c '^sysctl --system$' "$CALLS" || true
}

# The findings of this run with the id <id>, as a JSON array.
finding() {
  sudo jq -c --arg id "$1" '[.findings // [] | .[] | select(.id == $id)]' "$RUN_JSON"
}

# A UFW sysctl file that sets a key of the baseline to another value, so
# that harden aligns it and loads the sysctl files a second time.
plant_overriding_ufw_sysctl() {
  printf 'net/ipv4/conf/all/log_martians=0\n' > "$UFW_SYSCTL"
}

@test "harden loads the sysctl baseline and records no finding when sysctl succeeds" {
  run_harden
  [ -f /etc/sysctl.d/99-linux-setup.conf ]
  [ "$(system_loads)" -eq 1 ]
  [ "$(finding sysctl.baseline_not_applied | jq 'length')" -eq 0 ]
}

# A failure is a warning and the finding sysctl.baseline_not_applied, and
# the run goes on, as a failed reload of Fail2ban is (jail_reload.bats).
@test "a failed sysctl --system is a warning and a finding, not the end of the run" {
  touch "$STUB/sysctl.fails"
  run_harden
  [ "$(system_loads)" -eq 1 ]
  [[ "$output" == *"sysctl --system failed"* ]]
  local found
  found="$(finding sysctl.baseline_not_applied)"
  [ "$(jq 'length' <<<"$found")" -eq 1 ]
  [ "$(jq -r '.[0].severity' <<<"$found")" = "medium" ]
  [ "$(jq -r '.[0].status' <<<"$found")" = "unfixed" ]
  [ "$(jq -r '.[0].source' <<<"$found")" = "sysctl" ]
  # The run went on to its end.
  grep -q '^systemctl enable --now auditd fail2ban apparmor$' "$CALLS"
  [ "$(sudo jq -r '.finished // empty' "$RUN_JSON")" != "" ]
}

# The second load, after UFW's file was aligned, fails as well: one finding
# for the run, not one per load.
@test "a run whose two loads fail records the finding once" {
  touch "$STUB/sysctl.fails"
  plant_overriding_ufw_sysctl
  run_harden
  [ "$(system_loads)" -eq 2 ]
  [ "$(finding sysctl.baseline_not_applied | jq 'length')" -eq 1 ]
}
