#!/usr/bin/env bats
# A run through the backend reads the JSON of that run and of no other.
# A run's log and JSON in /var/log/linux-setup are named after a time
# stamp to the second, provision-security_<stamp>.{log,json}. The backend
# (run_provision) chooses a stamp no earlier run has used and hands it to
# provision-security.sh in LS_RUN_STAMP; the script takes it when it is a
# stamp and the one of its clock otherwise. Fixed (PIN turned): the script
# always took the stamp of its clock, the backend that of its own, and the
# backend read another run's JSON when the two differed.
# Runs as root on the disposable CI runner with a stubbed PATH; skipped
# everywhere else, because it writes below /var/log and /var/lib.
#
# date is a stub as well: while the file $STUB/date.stamp exists,
# `date +%F_%H%M%S`, the script's own stamp, prints its content; every
# other call goes to the real date.

setup() {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  SCRIPT="$REPO_ROOT/scripts/provision-security.sh"
  LOG_DIR="/var/log/linux-setup"
  STATE="/var/lib/linux-setup/state/latest.json"
  STUB="$(mktemp -d)"
  CALLS="$STUB/calls.log"
  : > "$CALLS"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sshd sysctl curl gpg; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$STUB/sudo"
  chmod +x "$STUB/sudo"
  cat > "$STUB/date" <<EOF
#!/usr/bin/env bash
if [ "\$*" = "+%F_%H%M%S" ] && [ -f "$STUB/date.stamp" ]; then
  cat "$STUB/date.stamp"
  exit 0
fi
exec $(command -v date) "\$@"
EOF
  chmod +x "$STUB/date"
  sudo mkdir -p "$LOG_DIR"
  sudo rm -f "$STATE"
  # The run files there before the test; teardown removes the others.
  sudo find "$LOG_DIR" -maxdepth 1 -name 'provision-security_*' -printf '%p\n' > "$STUB/before"
}

teardown() {
  [ -n "${STUB:-}" ] || return 0
  sudo find "$LOG_DIR" -maxdepth 1 -name 'provision-security_*' -printf '%p\n' \
    | grep -vxF -f "$STUB/before" > "$STUB/created" || true
  sudo xargs -r -d '\n' -a "$STUB/created" rm -f --
  rm -rf "$STUB"
}

# Runs a fix of provision-security.sh as root with the stubbed PATH; the
# arguments (NAME=VALUE) go into its environment.
script_fix() {
  run sudo env PATH="$STUB:$PATH" "$@" bash "$SCRIPT" fix --fix lynis.KRNL-5830
}

# The run JSON the script names in its output.
json_of_output() {
  printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1
}

state() {
  sudo jq -r "$1" "$STATE"
}

@test "the script names its log and JSON after the stamp it is given" {
  script_fix LS_RUN_STAMP=2001-02-03_040506
  [ "$status" -eq 0 ]
  local json
  json="$(json_of_output)"
  [ -n "$json" ]
  sudo test -f "$json"
  [ "$json" = "$LOG_DIR/provision-security_2001-02-03_040506.json" ]
  [ "$(sudo jq -r .fix_applied "$json")" = "true" ]
  sudo grep -q 'Done. Logs under' "$LOG_DIR/provision-security_2001-02-03_040506.log"
}

@test "the script takes the stamp of its clock when the value it is given is not a stamp" {
  local -a names=("empty" "a path" "a stamp with a suffix" "a stamp and a newline")
  local -a values=("" "/tmp/2001-02-03_040506" "2001-02-03_040506x" $'2001-02-03_040506\n')
  local i json
  for i in "${!names[@]}"; do
    echo "case: ${names[$i]}"
    script_fix "LS_RUN_STAMP=${values[$i]}"
    [ "$status" -eq 0 ]
    json="$(json_of_output)"
    [[ "$json" =~ ^/var/log/linux-setup/provision-security_[0123456789]{4}-[0123456789]{2}-[0123456789]{2}_[0123456789]{6}\.json$ ]]
    [ "$json" != "$LOG_DIR/provision-security_2001-02-03_040506.json" ]
    [ "$(sudo jq -r .fix_applied "$json")" = "true" ]
    sudo grep -q 'Done. Logs under' "${json%.json}.log"
  done
}

@test "a run whose output already goes to its log writes it there once" {
  # As run_provision starts the script: standard output and error are the
  # log of the run's stamp, opened for writing from its start. The script
  # then writes there through that descriptor alone; its tee onto the same
  # file appended a second copy of the end of the output. fd 3, a pipe
  # that every process of the run inherits (tee as well), keeps the call
  # from returning before the last of them has ended.
  echo 2001-02-03_040507 > "$STUB/date.stamp"
  local log="$LOG_DIR/provision-security_2001-02-03_040507.log"
  run sudo env PATH="$STUB:$PATH" bash -o pipefail -c \
    '{ bash "$1" fix --fix lynis.KRNL-5830 > "$2" 2>&1; } 3>&1 | cat' _ "$SCRIPT" "$log"
  [ "$status" -eq 0 ]
  sudo grep -q 'Package manager: apt' "$log"
  local last
  last="$(sudo grep -c 'Done. Logs under' "$log")"
  echo "tee: $(tee --version | head -n 1)"
  echo "lines with the run's last message in its log: $last"
  [ "$last" -eq 1 ]
}

@test "the CLI fix reports the outcome of its own run, not that of an earlier run with its stamp" {
  # An earlier run left a JSON of a failed fix under each stamp from two
  # seconds ago to a minute ahead: whichever second the backend's clock
  # reads, another run's JSON has that stamp. The script's clock reads
  # another second (the date stub), as when the second changes between
  # the backend's stamp and the script's.
  echo 2001-02-03_040508 > "$STUB/date.stamp"
  sudo bash -c '
    now="$EPOCHSECONDS"
    for ((i = -2; i <= 60; i++)); do
      printf "%s" "{\"mode\":\"fix\",\"fix_applied\":\"false\",\"fix_error\":\"an earlier run\"}" \
        > "$1/provision-security_$(printf "%(%F_%H%M%S)T" "$((now + i))").json"
    done' _ "$LOG_DIR"
  run sudo env PATH="$STUB:$PATH" python3 "$REPO_ROOT/backend/linux_setup_cli.py" fix lynis.KRNL-5830 --yes
  [ "$status" -eq 0 ]
  [ "$(state .fix_applied)" = "true" ]
  [ "$(state .fix_note)" = "Reboot required" ]
  [ "$(sudo jq -r .fix_applied "$(state .artifacts.json)")" = "true" ]
  # The earlier run's files are as it left them.
  [ "$(sudo grep -l 'an earlier run' "$LOG_DIR"/provision-security_*.json | wc -l)" -eq 63 ]
  # The run's log holds its output once.
  [ "$(sudo grep -c 'Done. Logs under' "$(state .artifacts.log)")" -eq 1 ]
}
