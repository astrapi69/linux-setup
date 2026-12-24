#!/usr/bin/env bats
# The TUI's install entry (action_install_stack in scripts/linux-setup-ui.sh)
# runs provision-security.sh harden, the one way linux-setup installs its
# security stack, as root through sudo, after the CLI's preview of its plan
# for the picked profile and a yes. harden runs for
# minutes: its output goes to the terminal while it runs, and a box at the
# end says how the run ended and holds the output.
#
# The tests drive a copy of the TUI whose provision-security.sh is a
# stand-in, with stand-ins for whiptail, sudo and jq first in PATH and a
# call log; nothing runs as root and nothing is written outside $STUB. The
# copy has the real backend/ beside scripts/, as a checkout and the
# installed tree have it, so that the CLI the TUI starts is the real one.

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
  cp -a "$REPO_ROOT/backend" "$TREE/backend"

  # The stand-in for harden logs its arguments, prints a line in colour as
  # harden's log() does and a line on standard error, and exits with
  # $STUB_EXIT. In plan mode it writes a plan of one action to $LS_PLAN_OUT,
  # where the CLI's plan (run_plan) reads it, and exits 0.
  cat > "$TREE/scripts/provision-security.sh" <<'EOF'
#!/usr/bin/env bash
{ printf 'provision-security.sh'; printf ' [%s]' "$@"; printf '\n'; } >> "$STUB_CALLS"
if [ "${1:-}" = plan ]; then
  if [ "${STUB_PLAN_EXIT:-0}" -ne 0 ]; then
    echo "stand-in: the plan failed" >&2
    exit "$STUB_PLAN_EXIT"
  fi
  printf '{"mode": "plan", "profile": "%s", "actions": [{"type": "config", "target": "/etc/stand-in.conf", "action": "create"}]}\n' "${3:-desktop}" > "$LS_PLAN_OUT"
  exit 0
fi
printf '\033[1;34m== %s\033[0m\n' "stand-in: installing packages"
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

@test "install runs provision-security.sh harden as root through sudo after a yes" {
  run_tui install yes
  [ "$status" -eq 0 ]
  grep -qxF "sudo [bash] [$TREE/scripts/provision-security.sh] [harden] [--profile] [desktop]" "$STUB_CALLS"
  grep -qxF "provision-security.sh [harden] [--profile] [desktop]" "$STUB_CALLS"
  # harden is the one command that runs as root.
  [ "$(grep -c '^sudo ' "$STUB_CALLS")" -eq 1 ]
}

@test "install runs nothing as root and no harden when the answer is no" {
  run_tui install no
  [ "$status" -eq 0 ]
  run grep -E '^sudo |^provision-security\.sh \[harden\]' "$STUB_CALLS"
  [ "$status" -ne 0 ]
}

@test "the question before the run names harden with its profile, its effect on SSH login and the preview" {
  run_tui install no
  run grep -F -- '[--yesno]' "$STUB_CALLS"
  [ "$status" -eq 0 ]
  [[ "$output" == *"provision-security.sh harden --profile desktop"* ]]
  [[ "$output" == *"password login and root login over SSH"* ]]
  [[ "$output" == *"harden applies it only where scripts/check-ssh-key-login.sh confirms key login over SSH for you"* ]]
  [[ "$output" == *"otherwise it leaves SSH as it is"* ]]
  [[ "$output" == *"the plan of the preview"* ]]
}

@test "install shows the CLI's plan for its profile before its question" {
  run_tui install no
  [ "$status" -eq 0 ]
  grep -qxF "provision-security.sh [plan] [--profile] [desktop]" "$STUB_CALLS"
  # The preview box comes before the question.
  local preview question
  preview="$(grep -n -F -- '[--textbox]' "$STUB_CALLS" | head -n 1 | cut -d: -f1)"
  question="$(grep -n -F -- '[--yesno]' "$STUB_CALLS" | head -n 1 | cut -d: -f1)"
  [ -n "$preview" ]
  [ -n "$question" ]
  [ "$preview" -lt "$question" ]
  grep -qF '[--title] [Preview of harden, profile desktop] [--textbox]' "$STUB_CALLS"
  grep -qxF "Profile: desktop" "$STUB_BOXES/0"
  grep -qF "[create] /etc/stand-in.conf" "$STUB_BOXES/0"
}

@test "a preview that failed asks nothing and runs nothing as root" {
  export STUB_PLAN_EXIT=4
  run_tui install yes
  [ "$status" -eq 0 ]
  grep -qF '[--title] [Preview of harden, profile desktop (FAILED, exit code 1)] [--textbox]' "$STUB_CALLS"
  grep -qF "Preview failed: plan failed (rc=4)" "$STUB_BOXES/0"
  run grep -F -- '[--yesno]' "$STUB_CALLS"
  [ "$status" -ne 0 ]
  run grep -E '^sudo |^provision-security\.sh \[harden\]' "$STUB_CALLS"
  [ "$status" -ne 0 ]
  grep -qF 'Nothing was installed' "$STUB_CALLS"
}

@test "install previews and runs harden with the profile picked under plan" {
  run_tui plan server install yes
  [ "$status" -eq 0 ]
  [ "$(grep -c -xF "provision-security.sh [plan] [--profile] [server]" "$STUB_CALLS")" -eq 2 ]
  grep -qxF "sudo [bash] [$TREE/scripts/provision-security.sh] [harden] [--profile] [server]" "$STUB_CALLS"
  run grep -F -- '[--yesno]' "$STUB_CALLS"
  [[ "$output" == *"provision-security.sh harden --profile server"* ]]
}

@test "the output of the run shows on the terminal while it runs" {
  run_tui install yes
  [ "$status" -eq 0 ]
  [[ "$output" == *"stand-in: installing packages"* ]]
  [[ "$output" == *"stand-in: a line on standard error"* ]]
}

@test "a box at the end says how the run ended and holds its output without colour codes" {
  local code first
  for code in 0 3; do
    rm -f "$STUB_BOXES"/*
    : > "$STUB_CALLS"
    export STUB_EXIT="$code"
    run_tui install yes
    echo "exit code of the run: $code"
    # The TUI goes on after the run and ends at the next menu.
    [ "$status" -eq 0 ]
    [ "$(grep -c -F -- '[--menu]' "$STUB_CALLS")" -eq 2 ]
    # Box 0 is the preview, box 1 the run's.
    [ -f "$STUB_BOXES/1" ]
    [ ! -e "$STUB_BOXES/2" ]
    first="$(head -n 1 "$STUB_BOXES/1")"
    if [ "$code" -eq 0 ]; then
      [ "$first" = "Finished: exit code 0." ]
      grep -qF '[--title] [Install Security Stack: finished] [--textbox]' "$STUB_CALLS"
    else
      [[ "$first" == "FAILED: exit code 3."* ]]
      grep -qF '[--title] [Install Security Stack (FAILED, exit code 3)] [--textbox]' "$STUB_CALLS"
    fi
    grep -qx '== stand-in: installing packages' "$STUB_BOXES/1"
    grep -qx 'stand-in: a line on standard error' "$STUB_BOXES/1"
    run grep -c $'\033' "$STUB_BOXES/1"
    [ "$output" = 0 ]
  done
}
