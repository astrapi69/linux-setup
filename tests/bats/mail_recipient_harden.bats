#!/usr/bin/env bats
# harden writes mail.recipient from the system settings into security.env,
# a file root shells source (etc/cron.daily/chkrootkit.sh), only as one
# e-mail address. A stored value that is not one (written by an earlier
# version, or by hand) is not written: harden sets CHKROOTKIT_MAIL_TO=""
# instead, so no mail is sent, keeps every other line, and reports the
# finding settings.mail_recipient_invalid.
# LS_SETTINGS_FILE and LS_SECURITY_ENV put both files into the test's
# directory. Runs as root on the disposable CI runner with a stubbed PATH,
# skipped everywhere else, because harden installs below /etc.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sshd sysctl curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec cat\n' > "$STUB/tee"
  chmod +x "$STUB/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  SETTINGS="$STUB/settings.json"
  ENV_FILE="$STUB/security.env"
  printf 'EMAIL="x@y.z"\nCHKROOTKIT_MAIL_TO="old@example.org"\n' > "$ENV_FILE"
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  sudo rm -rf "$STUB"
}

# Runs harden with the settings in $SETTINGS and leaves the path of the
# run's JSON in $RUN_JSON, taken from the run's own output.
harden() {
  run sudo env PATH="$STUB:$PATH" LS_SETTINGS_FILE="$SETTINGS" LS_SECURITY_ENV="$ENV_FILE" \
    bash "$REPO_ROOT/scripts/provision-security.sh" harden
  if [ "$status" -ne 0 ]; then
    printf '%s\n' "$output" >&2
  fi
  [ "$status" -eq 0 ]
  RUN_JSON="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$RUN_JSON" ]
}

# The findings of this run with the id $1, as a JSON array.
finding() {
  sudo jq -c --arg id "$1" '[.findings // [] | .[] | select(.id == $id)]' "$RUN_JSON"
}

@test "harden writes a stored address into security.env and keeps the other lines" {
  printf '{"mail.recipient": "first.last+tag@sub.example.org"}' > "$SETTINGS"
  harden
  [ "$(sudo cat "$ENV_FILE")" = "$(printf 'EMAIL="x@y.z"\nCHKROOTKIT_MAIL_TO="first.last+tag@sub.example.org"')" ]
  [ "$(finding settings.mail_recipient_invalid | jq 'length')" -eq 0 ]
}

@test "harden writes no stored recipient that is not an address and reports it" {
  printf '{"mail.recipient": "a\\"b@example.org"}' > "$SETTINGS"
  [ "$(jq -r '.["mail.recipient"]' "$SETTINGS")" = 'a"b@example.org' ]
  harden
  [ "$(sudo cat "$ENV_FILE")" = "$(printf 'EMAIL="x@y.z"\nCHKROOTKIT_MAIL_TO=""')" ]
  local invalid
  invalid="$(finding settings.mail_recipient_invalid)"
  [ "$(jq 'length' <<<"$invalid")" -eq 1 ]
  [ "$(jq -r '.[0] | [.severity, .status, .source] | join(" ")' <<<"$invalid")" = "medium unfixed settings" ]
  [ -n "$(jq -r '.[0].title' <<<"$invalid")" ]
}
