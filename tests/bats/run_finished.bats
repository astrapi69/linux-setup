#!/usr/bin/env bats
# A run of provision-security.sh marks its run JSON as complete: `finished`
# is the last JSON write, so a reader (the backend's GetLatest) can tell a
# run that ended from one still going or one that died.
# Runs as root on the disposable CI runner; skipped everywhere else, because
# harden installs below /etc and /usr/local/lib.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  local cmd
  for cmd in apt apt-get systemctl rkhunter chkrootkit lynis sysctl curl gpg python3 sshd; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  # ufw: inactive, and "--force enable" makes it active.
  cat > "$STUB/ufw" <<EOF
#!/usr/bin/env bash
case "\$1" in
  --force) touch "$STUB/ufw.active" ;;
  status) if [ -f "$STUB/ufw.active" ]; then echo "Status: active"; else echo "Status: inactive"; fi ;;
esac
exit 0
EOF
  chmod +x "$STUB/ufw"
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  sudo rm -f /usr/share/polkit-1/actions/org.astrapi.linux-setup.policy
  sudo rm -f /etc/dbus-1/system.d/org.astrapi.LinuxSetup1.conf
  sudo rm -f /etc/systemd/system/linux-setupd.service
  sudo rm -rf /usr/local/lib/linux-setup/backend
  rm -rf "$STUB"
}

# Runs provision-security.sh and leaves the path of that run's JSON in
# $RUN_JSON, taken from the run's own output.
provision() {
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" "$@"
  [ "$status" -eq 0 ]
  RUN_JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$RUN_JSON" ]
}

@test "an audit run leaves the run JSON without a completion key" {
  provision audit
  [ "$(sudo jq -r '.mode' "$RUN_JSON")" = "audit" ]
  # PIN: today no run marks its JSON as complete.
  run sudo jq -e 'has("finished")' "$RUN_JSON"
  [ "$status" -ne 0 ]
}

@test "a harden run leaves the run JSON without a completion key" {
  provision harden
  [ "$(sudo jq -r '.mode' "$RUN_JSON")" = "harden" ]
  # PIN: today no run marks its JSON as complete.
  run sudo jq -e 'has("finished")' "$RUN_JSON"
  [ "$status" -ne 0 ]
}

@test "a fix run leaves the run JSON without a completion key" {
  provision fix --fix firewall.disabled
  [ "$(sudo jq -r '.mode' "$RUN_JSON")" = "fix" ]
  # PIN: today no run marks its JSON as complete.
  run sudo jq -e 'has("finished")' "$RUN_JSON"
  [ "$status" -ne 0 ]
}

@test "a run that stops early leaves a run JSON without finished" {
  # An unknown profile stops the script after it created its run JSON.
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" audit --profile no-such-profile
  [ "$status" -ne 0 ]
  local newest
  newest="$(sudo bash -c 'ls /var/log/linux-setup/provision-security_*.json | sort | tail -n 1')"
  [ -n "$newest" ]
  run sudo jq -e 'has("finished")' "$newest"
  [ "$status" -ne 0 ]
}
