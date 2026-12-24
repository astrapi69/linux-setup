#!/usr/bin/env bats
# install-falco.sh on a host where Falco is installed, its local rules are
# in place and its driver unit runs: harden calls it on every run (issue
# #151). A running Falco keeps the rules it read at its start, so it is
# restarted when the run installed the package or changed the rules, and
# left alone otherwise. A unit that is not active is started; another
# driver unit that runs is stopped, since the driver units of the package
# are alternatives without Conflicts= between them.
# Runs as root on the disposable CI runner with a stubbed PATH: systemctl
# keeps which units are active and records every call, dpkg reports the
# Falco package installed. Skipped everywhere else, because the installer
# writes below /etc/falco.

RULES=/etc/falco/falco_rules.local.yaml

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  BACKUPS="$STUB/backups"
  local cmd
  for cmd in apt apt-get curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # dpkg: the Falco package is installed; every other question goes to the
  # real dpkg.
  cat > "$STUB/dpkg" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "-s" ] && [ "${2:-}" = "falco" ]; then exit 0; fi
exec /usr/bin/dpkg "$@"
EOF
  chmod +x "$STUB/dpkg"
  # systemctl: list-unit-files prints the unit files of the layout; show
  # prints the unit a name stands for (falco.service is an alias of the
  # unit in falco-id); is-active answers from the list "active"; enable
  # --now, start and restart put a unit on it, stop takes units off it. It
  # runs as root and writes the list in place, so that it stays the test's
  # file.
  cat > "$STUB/systemctl" <<'EOF'
#!/usr/bin/env bash
dir="$(dirname "$0")"
echo "systemctl $*" >> "$dir/calls.log"
last="${!#}"
case "$1" in
  list-unit-files) cat "$dir/unit-files" ;;
  show)
    if [ "$last" = falco.service ]; then cat "$dir/falco-id"; else echo "$last"; fi
    ;;
  is-active)
    grep -qxF -- "$last" "$dir/active" || exit 3
    ;;
  enable | start | restart)
    if [ "$1" != enable ] || [ "${2:-}" = "--now" ]; then
      grep -qxF -- "$last" "$dir/active" || echo "$last" >> "$dir/active"
    fi
    ;;
  stop)
    shift
    for unit in "$@"; do
      { grep -vxF -- "$unit" "$dir/active" || true; } > "$dir/active.new"
      cat "$dir/active.new" > "$dir/active"
      rm -f "$dir/active.new"
    done
    ;;
esac
exit 0
EOF
  chmod +x "$STUB/systemctl"
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  # A package without falco-bpf.service, whose falco.service is an alias of
  # the modern-bpf unit (#141).
  printf '%s enabled enabled\n' falco-custom.service falco-kmod.service falco-modern-bpf.service \
    falcoctl-artifact-follow.service > "$STUB/unit-files"
  printf 'falco-modern-bpf.service\n' > "$STUB/falco-id"
  printf 'falco-modern-bpf.service\n' > "$STUB/active"
  if sudo test -f "$RULES"; then
    sudo cp -a "$RULES" "$STUB/rules.saved"
  fi
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  if [ -f "$STUB/rules.saved" ]; then
    sudo cp -a "$STUB/rules.saved" "$RULES"
  else
    sudo rm -f "$RULES"
  fi
  # The backup directory is created by root.
  sudo rm -rf "$STUB"
}

run_installer() {
  : > "$CALLS"
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" \
    bash "$REPO_ROOT/scripts/install-falco.sh"
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
}

# The number of calls that match the pattern $1.
calls() {
  grep -c -E "$1" "$CALLS" || true
}

# Number of backups of the local rules.
backup_count() {
  sudo bash -c 'ls -1 "$1" 2>/dev/null | grep -c "^falco_rules.local.yaml_[0-9]" || true' _ "$BACKUPS"
}

# Inode, modification and status change time of the local rules.
rules_stamp() {
  sudo stat -c '%i %y %z' "$RULES"
}

@test "with the package installed, the rules in place and the driver unit active, the installer stops and restarts no Falco unit" {
  run_installer
  sudo cmp "$REPO_ROOT/security/config/falco_rules_local.yaml" "$RULES"
  local stamp backups
  stamp="$(rules_stamp)"
  backups="$(backup_count)"
  sleep 1
  run_installer
  cat "$CALLS"
  [ "$(calls '^systemctl (stop|restart|start) ')" -eq 0 ]
  [ "$(rules_stamp)" = "$stamp" ]
  [ "$(backup_count)" -eq "$backups" ]
  grep -qx falco-modern-bpf.service "$STUB/active"
}

@test "a changed rules file is installed and backed up once and gives exactly one restart of the driver unit" {
  run_installer
  local backups
  backups="$(backup_count)"
  printf 'changed between the runs\n' | sudo tee "$RULES" > /dev/null
  run_installer
  cat "$CALLS"
  sudo cmp "$REPO_ROOT/security/config/falco_rules_local.yaml" "$RULES"
  [ "$(backup_count)" -eq $((backups + 1)) ]
  [ "$(calls '^systemctl restart ')" -eq 1 ]
  [ "$(calls '^systemctl restart falco-modern-bpf\.service$')" -eq 1 ]
  [ "$(calls '^systemctl stop ')" -eq 0 ]
}

@test "a driver unit that is not active is started, not restarted" {
  run_installer
  : > "$STUB/active"
  run_installer
  cat "$CALLS"
  grep -qx falco-modern-bpf.service "$STUB/active"
  [ "$(calls '^systemctl enable --now falco-modern-bpf\.service$')" -eq 1 ]
  [ "$(calls '^systemctl restart ')" -eq 0 ]
}

@test "another driver unit that runs is stopped, the selected unit and its alias are not" {
  # A package that has falco-bpf.service as well.
  printf '%s enabled enabled\n' falco-bpf.service falco-custom.service falco-kmod.service \
    falco-modern-bpf.service > "$STUB/unit-files"
  run_installer
  printf '%s\n' falco-modern-bpf.service falco-bpf.service > "$STUB/active"
  run_installer
  cat "$CALLS"
  grep -qx falco-modern-bpf.service "$STUB/active"
  [ "$(grep -cx falco-bpf.service "$STUB/active" || true)" -eq 0 ]
  [ "$(calls '^systemctl stop falco-bpf\.service$')" -eq 1 ]
  [ "$(calls '^systemctl (stop|restart) (.* )?falco-modern-bpf\.service( |$)')" -eq 0 ]
  [ "$(calls '^systemctl stop (.* )?falco\.service( |$)')" -eq 0 ]
}
