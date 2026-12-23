#!/usr/bin/env bats
# harden started from the installed tree. The daemon and the installed CLI
# run /usr/local/lib/linux-setup/scripts/provision-security.sh, the copy an
# earlier harden put there, not the one in the repository checkout. That
# run's repository root is the installed tree itself.
# Runs as root on the disposable CI runner with a stubbed PATH; skipped
# everywhere else, because harden installs below /usr/local/lib and /etc.

LS_BASE=/usr/local/lib/linux-setup

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sshd sysctl curl gpg aide augenrules; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  # No venv and no pip install, but the real python3 for the report writers.
  cat > "$STUB/python3" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = "-m" ] && exit 0
exec /usr/bin/python3 "$@"
EOF
  chmod +x "$STUB/python3"
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  # A tree left by another test file would hide what the first harden of
  # this test installs.
  sudo rm -rf "$LS_BASE"
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  sudo rm -f /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
  sudo rm -f /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf
  sudo rm -f /etc/systemd/system/linux-setupd.service
  sudo rm -rf "$LS_BASE"
  rm -rf "$STUB"
}

harden() {
  run sudo env PATH="$STUB:$PATH" bash "$1/scripts/provision-security.sh" harden
}

# The first harden, from the checkout, installs the tree.
install_tree() {
  harden "$REPO_ROOT"
  [ "$status" -eq 0 ]
  [ -f "$LS_BASE/scripts/provision-security.sh" ]
}

@test "harden from the installed tree runs to its end" {
  install_tree
  : > "$CALLS"
  harden "$LS_BASE"
  echo "$output" | tail -n 15
  # PIN: today the run stops where it deploys the daemon: install refuses
  # to copy the tree's files onto themselves, and the same happens to the
  # script of the AIDE timer before that.
  [ "$status" -ne 0 ] # PIN
  [[ "$output" != *"Done. Logs under:"* ]] # PIN
  [[ "$output" == *"are the same file"* ]] # PIN
  [[ "$output" == *"AIDE installation failed"* ]] # PIN
  # PIN: it never reaches the steps after the deployment of the daemon.
  run grep -e '^systemctl enable --now linux-setupd.service' -e '^systemctl enable --now security-check.timer' "$CALLS"
  [ "$status" -ne 0 ] # PIN
}

@test "harden from the installed tree keeps the tree and the daemon's files as the checkout has them" {
  install_tree
  harden "$LS_BASE"
  echo "$output" | tail -n 15
  [ "$status" -ne 0 ] # PIN: see above
  local file
  for file in backend/linux_setupd.py backend/auth.py scripts/provision-security.sh \
    scripts/common.sh scripts/verify-security-json.sh security/config/sysctl-hardening.conf gui/consent.py; do
    cmp "$REPO_ROOT/$file" "$LS_BASE/$file"
  done
  cmp "$REPO_ROOT/packaging/polkit/org.astrapi.linux-setup.policy" \
    /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
  cmp "$REPO_ROOT/packaging/dbus/org.astrapi.LinuxSetup1.conf" \
    /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf
  cmp "$REPO_ROOT/etc/logrotate.d/linux-setup" /etc/logrotate.d/linux-setup
}

@test "the installed tree holds every source that harden installs from" {
  install_tree
  # What provision-security.sh reads below its repository root, apart from
  # the trees it copies as a whole (backend, scripts, security, gui).
  # PIN: today the tree lacks the polkit policy, the bus configuration and
  # the logrotate entry, which harden installs from its repository root.
  [ ! -e "$LS_BASE/packaging" ] # PIN
  [ ! -e "$LS_BASE/etc" ] # PIN
}
