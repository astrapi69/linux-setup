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
  # tee passes the output through and records the arguments it got: the
  # run's log file, which the run hands to tee before anything can stop it.
  cat > "$STUB/tee" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$STUB/tee.args"
exec cat
EOF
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

@test "an audit run ends with finished as the last key of its run JSON" {
  provision audit
  [ "$(sudo jq -r '.mode' "$RUN_JSON")" = "audit" ]
  [ "$(sudo jq -r 'keys_unsorted[-1]' "$RUN_JSON")" = "finished" ]
  run date -d "$(sudo jq -r '.finished' "$RUN_JSON")" +%s
  [ "$status" -eq 0 ]
}

@test "a harden run ends with finished as the last key of its run JSON" {
  provision harden
  [ "$(sudo jq -r '.mode' "$RUN_JSON")" = "harden" ]
  [ "$(sudo jq -r 'keys_unsorted[-1]' "$RUN_JSON")" = "finished" ]
}

@test "a fix run ends with finished as the last key of its run JSON" {
  provision fix --fix firewall.disabled
  [ "$(sudo jq -r '.mode' "$RUN_JSON")" = "fix" ]
  [ "$(sudo jq -r 'keys_unsorted[-1]' "$RUN_JSON")" = "finished" ]
}

@test "a run that stops early leaves a run JSON without finished" {
  # An unknown profile stops the script after it created its run JSON.
  run sudo env PATH="$STUB:$PATH" bash "$REPO_ROOT/scripts/provision-security.sh" audit --profile no-such-profile
  # die() in provision-security.sh: exit 1 with the reason
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unknown profile: no-such-profile"* ]]
  # This run's JSON, not the newest one in the shared directory. A run that
  # stops this early does not log the path of its JSON, so it is taken from
  # the log file the run gave to tee: provision-security.sh names both
  # provision-security_<time stamp> (LOG_FILE, JSON_FILE).
  local log j
  log="$(grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.log' "$STUB/tee.args" | tail -n 1)"
  [ -n "$log" ]
  j="${log%.log}.json"
  sudo test -f "$j"
  # jq -e: exit 1 when the last value is false
  run sudo jq -e 'has("finished")' "$j"
  [ "$status" -eq 1 ]
  [ "$output" = "false" ]
}
