#!/usr/bin/env bats
# The TUI's install entry (action_install_stack in scripts/linux-setup-ui.sh).
# Pins today's behaviour: after a yes it runs install-security.sh from
# scripts/, without sudo, through run_cmd, which keeps the output until the
# run has ended and then shows it in a message box. The change to one
# installation path turns these assertions.
#
# The tests drive a copy of the TUI whose installer is a stand-in, with
# stand-ins for whiptail, sudo and jq first in PATH and a call log; nothing
# runs as root and nothing is written outside $STUB.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  export STUB_CALLS="$STUB/calls.log"
  export STUB_ANSWERS="$STUB/answers"
  export STUB_BOXES="$STUB/boxes"
  export STUB_EXIT=0
  : > "$STUB_CALLS"
  : > "$STUB_ANSWERS"
  mkdir -p "$STUB_BOXES" "$STUB/bin"

  # The TUI and the scripts it sources and starts when it starts
  # (init_scripts.sh), copied with their modes.
  TREE="$STUB/tree"
  mkdir -p "$TREE/scripts"
  local f
  for f in linux-setup-ui.sh init_scripts.sh print_messages.sh detect_script_permissions.sh detect_os.sh; do
    cp -a "$REPO_ROOT/scripts/$f" "$TREE/scripts/$f"
  done

  # The stand-in for the installer logs its name, its arguments and its
  # working directory, prints a line and a line on standard error, and
  # exits with $STUB_EXIT. Without arguments printf(1) would still print
  # its format once, as " []", so the arguments are logged only when there
  # are some.
  cat > "$TREE/scripts/install-security.sh" <<'EOF'
#!/usr/bin/env bash
{ printf 'install-security.sh'; [ "$#" -eq 0 ] || printf ' [%s]' "$@"; printf ' in %s\n' "$PWD"; } >> "$STUB_CALLS"
echo "stand-in: installing packages"
echo "stand-in: a line on standard error" >&2
exit "$STUB_EXIT"
EOF

  # whiptail(1) prints the chosen menu tag on stderr and answers a yes/no box
  # with its exit status. The stand-in logs every call with one [field] per
  # argument and keeps a copy of the file a text box shows, numbered in call
  # order. A menu or a yes/no box takes the next line of $STUB_ANSWERS: a
  # menu prints it, a yes/no box returns 0 for "yes" and 1 for anything
  # else. Without an answer left both return 1, as Cancel and No do. Any
  # other box returns 0.
  cat > "$STUB/bin/whiptail" <<'EOF'
#!/usr/bin/env bash
{ printf 'whiptail'; printf ' [%s]' "$@"; printf '\n'; } >> "$STUB_CALLS"
kind=""
prev=""
for arg in "$@"; do
  case "$arg" in
    --menu) kind=menu ;;
    --yesno) kind=yesno ;;
  esac
  if [ "$prev" = "--textbox" ]; then
    n=0
    while [ -e "$STUB_BOXES/$n" ]; do n=$((n + 1)); done
    cp -- "$arg" "$STUB_BOXES/$n"
  fi
  prev="$arg"
done
[ -n "$kind" ] || exit 0
[ -s "$STUB_ANSWERS" ] || exit 1
IFS= read -r answer < "$STUB_ANSWERS"
tail -n +2 "$STUB_ANSWERS" > "$STUB_ANSWERS.rest"
mv "$STUB_ANSWERS.rest" "$STUB_ANSWERS"
if [ "$kind" = yesno ]; then
  [ "$answer" = yes ]
  exit
fi
printf '%s' "$answer" >&2
EOF
  cat > "$STUB/bin/sudo" <<'EOF'
#!/usr/bin/env bash
{ printf 'sudo'; printf ' [%s]' "$@"; printf '\n'; } >> "$STUB_CALLS"
exec "$@"
EOF
  # The TUI only checks at its start that jq is there.
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/bin/jq"
  chmod +x "$STUB/bin/whiptail" "$STUB/bin/sudo" "$STUB/bin/jq"
}

teardown() {
  rm -rf "$STUB"
}

# run_tui <answer>...: start the TUI copy; the answers go, in order, to the
# menus and yes/no boxes it shows. At the next menu without an answer the
# TUI ends, as on Cancel.
run_tui() {
  printf '%s\n' "$@" > "$STUB_ANSWERS"
  run env PATH="$STUB/bin:$PATH" bash "$TREE/scripts/linux-setup-ui.sh"
}

@test "install runs install-security.sh from scripts/ without sudo after a yes" {
  run_tui install yes
  [ "$status" -eq 0 ]
  grep -qxF "install-security.sh in $TREE/scripts" "$STUB_CALLS"
  run grep '^sudo ' "$STUB_CALLS"
  [ "$status" -ne 0 ]
}

@test "install runs nothing when the answer is no" {
  run_tui install no
  [ "$status" -eq 0 ]
  run grep -E '^(sudo|install-security\.sh) ' "$STUB_CALLS"
  [ "$status" -ne 0 ]
}

@test "the question before the run lists the single installers" {
  run_tui install no
  run grep -F -- '[--yesno]' "$STUB_CALLS"
  [ "$status" -eq 0 ]
  [[ "$output" == *"install-firewall.sh"* ]]
  [[ "$output" != *"provision-security.sh"* ]]
}

@test "the output of the run shows only after the end, in a message box" {
  run_tui install yes
  [ "$status" -eq 0 ]
  [[ "$output" != *"stand-in: installing packages"* ]]
  grep -qF '[--title] [Install Security Stack] [--msgbox] [stand-in: installing packages' "$STUB_CALLS"
  grep -qF 'stand-in: a line on standard error] [20] [100]' "$STUB_CALLS"
}

@test "a failed run shows the message box with FAILED in its title" {
  export STUB_EXIT=3
  run_tui install yes
  [ "$status" -eq 0 ]
  grep -qF '[--title] [Install Security Stack (FAILED)] [--msgbox]' "$STUB_CALLS"
  # No text box and no exit code in the title.
  [ ! -e "$STUB_BOXES/0" ]
  run grep -F 'exit code' "$STUB_CALLS"
  [ "$status" -ne 0 ]
}
