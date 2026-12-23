#!/usr/bin/env bats
# The services menu of the TUI (scripts/linux-setup-ui.sh) takes a unit name
# from an input box and hands it to systemctl. These tests pin how the name is
# checked (safe_unit) and how it reaches systemctl. They drive the real script
# with stand-ins for whiptail, sudo and systemctl first in PATH and a call log;
# nothing runs as root and nothing is written outside $STUB.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  TUI="$REPO_ROOT/scripts/linux-setup-ui.sh"
  STUB="$(mktemp -d)"
  export STUB_CALLS="$STUB/calls.log"
  export STUB_ANSWERS="$STUB/answers"
  : > "$STUB_CALLS"
  : > "$STUB_ANSWERS"

  # whiptail(1) prints the chosen menu tag or the typed input on stderr. The
  # stand-in logs every call with one [field] per argument, answers a menu or
  # an input box with the next line of $STUB_ANSWERS and exits 1, as Cancel
  # does, when no answer is left. A yes/no box is answered No; any other box
  # returns 0.
  cat > "$STUB/whiptail" <<'EOF'
#!/usr/bin/env bash
{ printf 'whiptail'; printf ' [%s]' "$@"; printf '\n'; } >> "$STUB_CALLS"
ask=0
for arg in "$@"; do
  case "$arg" in
    --yesno) exit 1 ;;
    --menu|--inputbox) ask=1 ;;
  esac
done
[ "$ask" -eq 1 ] || exit 0
[ -s "$STUB_ANSWERS" ] || exit 1
IFS= read -r answer < "$STUB_ANSWERS"
tail -n +2 "$STUB_ANSWERS" > "$STUB_ANSWERS.rest"
mv "$STUB_ANSWERS.rest" "$STUB_ANSWERS"
printf '%s' "$answer" >&2
EOF
  cat > "$STUB/sudo" <<'EOF'
#!/usr/bin/env bash
{ printf 'sudo'; printf ' [%s]' "$@"; printf '\n'; } >> "$STUB_CALLS"
exec "$@"
EOF
  cat > "$STUB/systemctl" <<'EOF'
#!/usr/bin/env bash
{ printf 'systemctl'; printf ' [%s]' "$@"; printf '\n'; } >> "$STUB_CALLS"
EOF
  chmod +x "$STUB/whiptail" "$STUB/sudo" "$STUB/systemctl"
}

teardown() {
  rm -rf "$STUB"
}

# check_unit <accepted|refused> <case> <name>: calls safe_unit from the sourced
# TUI and records a failure with the case name when the result differs.
check_unit() {
  local want="$1" label="$2" name="$3" got
  run env PATH="$STUB:$PATH" bash -c \
    'source "$1" >/dev/null 2>&1 || exit 99; safe_unit "$2"' _ "$TUI" "$name"
  case "$status" in
    0) got=accepted ;;
    1) got=refused ;;
    *) got="status $status" ;;
  esac
  if [ "$got" != "$want" ]; then
    echo "case '$label': safe_unit '$name' $got, expected $want"
    failed=1
  fi
}

# type_unit_name <verb> <name>: opens Services from the main menu, picks the
# verb, types the name, and quits at the next main menu.
type_unit_name() {
  printf '%s\n' services "$1" "$2" > "$STUB_ANSWERS"
  : > "$STUB_CALLS"
  run env PATH="$STUB:$PATH" bash "$TUI"
}

@test "safe_unit accepts the unit names systemd.unit(5) allows and refuses the rest" {
  failed=0
  local max_name long_name
  max_name="$(printf 'a%.0s' $(seq 247)).service"   # 255 characters
  long_name="$(printf 'a%.0s' $(seq 248)).service"  # 256 characters

  check_unit accepted "plain name without a suffix" "fail2ban"
  check_unit accepted "service unit" "fail2ban.service"
  check_unit accepted "dashes in the prefix" "falco-modern-bpf.service"
  check_unit accepted "dots in the prefix" "dbus-org.freedesktop.network1.service"
  check_unit accepted "timer unit" "linux-setup-security-check.timer"
  check_unit accepted "mount unit" "sys-kernel-debug.mount"
  check_unit accepted "255 characters, the limit" "$max_name"
  # PIN: the four names below are valid unit names that safe_unit refuses today.
  check_unit refused "template instance" "getty@tty1.service"                                  # PIN
  check_unit refused "template" "container-getty@.service"                                     # PIN
  check_unit refused "colon in the instance" "systemd-backlight@backlight:acpi_video0.service" # PIN
  check_unit refused "escaped character" 'systemd-cryptsetup@luks\x2d1234.service'             # PIN

  # PIN: the five names below are accepted today; each starts with a character
  # other than a letter or digit or is longer than 255 characters.
  check_unit accepted "two dots" "..service"                 # PIN
  check_unit accepted "leading dot" ".service"               # PIN
  check_unit accepted "leading dash" "-fail2ban.service"     # PIN
  check_unit accepted "leading underscore" "_fail2ban.service" # PIN
  check_unit accepted "256 characters" "$long_name"          # PIN
  check_unit refused "empty" ""
  check_unit refused "a space" "fail2ban service"
  check_unit refused "a path" "../fail2ban.service"
  check_unit refused "a glob pattern" "*.service"
  check_unit refused "a dollar sign" 'fail2ban$x.service'
  check_unit refused "a double quote" 'fail2ban".service'
  check_unit refused "a newline" "$(printf 'fail2ban\nauditd')"

  [ "$failed" -eq 0 ]
}

@test "services menu runs sudo systemctl with the verb and the typed unit as separate arguments" {
  local verb
  for verb in start stop enable disable; do
    type_unit_name "$verb" "fail2ban.service"
    [ "$status" -eq 0 ] || { echo "verb $verb: TUI exited $status: $output"; return 1; }
    grep -qxF "sudo [systemctl] [$verb] [fail2ban.service]" "$STUB_CALLS" \
      || { echo "verb $verb: no sudo call"; cat "$STUB_CALLS"; return 1; }
    grep -qxF "systemctl [$verb] [fail2ban.service]" "$STUB_CALLS" \
      || { echo "verb $verb: no systemctl call"; cat "$STUB_CALLS"; return 1; }
    [ "$(grep -c '^systemctl ' "$STUB_CALLS")" -eq 1 ] \
      || { echo "verb $verb: more than one systemctl call"; cat "$STUB_CALLS"; return 1; }
  done
}

@test "services menu refuses a typed name that is not a unit name" {
  local name
  for name in "fail2ban service" "-fail2ban.service" "../fail2ban.service"; do
    type_unit_name start "$name"
    [ "$status" -eq 0 ] || { echo "name '$name': TUI exited $status: $output"; return 1; }
    # PIN: today the name reaches systemctl and no refusal is shown.
    grep -qxF "systemctl [start] [$name]" "$STUB_CALLS" \
      || { echo "name '$name': expected today's systemctl call"; cat "$STUB_CALLS"; return 1; } # PIN
    run grep -q 'Invalid unit name' "$STUB_CALLS"
    [ "$status" -ne 0 ] || { echo "name '$name': unexpected refusal"; cat "$STUB_CALLS"; return 1; } # PIN
  done
}

@test "services menu hands the typed name to systemctl unchanged" {
  # Two backslashes are valid unit name characters; a second shell parsing
  # the command line turns them into one.
  local typed='a\\b.service'
  type_unit_name start "$typed"
  [ "$status" -eq 0 ]
  # PIN: today systemctl receives the name with one backslash.
  grep -qxF 'systemctl [start] [a\b.service]' "$STUB_CALLS" # PIN
}
