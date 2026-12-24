#!/usr/bin/env bats
# The default policies install-ufw.sh gives ufw with UFW_ENABLE=true:
# UFW_DEFAULT_IN and UFW_DEFAULT_OUT, each passed as `ufw --force default
# <policy>`. ufw takes a policy without a third word for the incoming
# direction (ufw 0.36.2, src/parser.py, UFWCommandDefault.parse: direction
# is "incoming" unless argv names one), and takes deny, allow or reject in
# any case, nothing else.
#
# install-ufw.sh runs from scripts/ (it sources ./init_scripts.sh). Here it
# runs as root on the disposable CI runner, skipped everywhere else, with a
# ufw that only records its arguments, a dpkg that says ufw is installed and
# a sudo that runs the command as it is. The backups of the UFW files go to
# a directory of the test and are dropped again, since the recording ufw
# changes no file.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in ufw dpkg systemctl apt-get; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  # root made the backup directory and the stderr file below STUB.
  sudo rm -rf "$STUB"
}

# <VAR=value>...: install-ufw.sh as root with these variables; its stderr
# goes to $STUB/stderr.
run_ufw_installer() {
  run sudo env PATH="$STUB:$PATH" LS_BACKUP_DIR="$STUB/backups" "$@" \
    bash -c 'cd "$1" && bash ./install-ufw.sh 2> "$2"' _ "$REPO_ROOT/scripts" "$STUB/stderr"
}

# The arguments of each `ufw ... default ...` call, one line per call.
default_calls() {
  grep '^ufw .*default' "$CALLS" || true
}

# PIN: the two calls name no direction.
@test "install-ufw.sh gives each default policy without a direction" {
  run_ufw_installer UFW_ENABLE=true
  [ "$status" -eq 0 ]
  [ "$(default_calls)" = "$(printf '%s\n' 'ufw --force default deny' 'ufw --force default allow')" ]
}

# PIN: the values given are passed as they are, without a direction.
@test "install-ufw.sh passes the policies it is given without a direction" {
  run_ufw_installer UFW_ENABLE=true UFW_DEFAULT_IN=reject UFW_DEFAULT_OUT=deny
  [ "$status" -eq 0 ]
  [ "$(default_calls)" = "$(printf '%s\n' 'ufw --force default reject' 'ufw --force default deny')" ]
}

# PIN: a value that is not a policy word reaches ufw.
@test "install-ufw.sh passes a value that is not a policy word to ufw" {
  run_ufw_installer UFW_ENABLE=true UFW_DEFAULT_IN=permit
  [ "$status" -eq 0 ]
  grep -qx 'ufw --force default permit' "$CALLS"
}

@test "install-ufw.sh without UFW_ENABLE runs no ufw, whatever the policies say" {
  run_ufw_installer UFW_DEFAULT_IN=permit UFW_DEFAULT_OUT=accept
  [ "$status" -eq 0 ]
  run grep '^ufw ' "$CALLS"
  [ "$status" -ne 0 ]
}
