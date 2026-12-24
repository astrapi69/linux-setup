# Stand-ins for the tests that drive the TUI (scripts/linux-setup-ui.sh),
# loaded with "load tui_stubs".
#
# tui_setup copies the TUI and the scripts it sources at its start into
# $TREE/scripts and the real backend/ beside them, as a checkout and the
# installed tree have it, so that the CLI the TUI starts is the real one. It
# puts stand-ins first in PATH: whiptail, sudo, and a python3 that logs its
# arguments and runs the real python3. provision-security.sh in the copy is
# a stand-in as well. Every call goes to the call log $STUB_CALLS, one line
# per call with one [field] per argument. Nothing runs as root and nothing
# is written outside $STUB: the TUI runs with $STUB/home as its home.

tui_setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  STUB="$(mktemp -d)"
  export STUB
  export STUB_CALLS="$STUB/calls.log"
  export STUB_ANSWERS="$STUB/answers"
  export STUB_BOXES="$STUB/boxes"
  export STUB_EXIT=0
  export STUB_PLAN_EXIT=0
  : > "$STUB_CALLS"
  : > "$STUB_ANSWERS"
  mkdir -p "$STUB_BOXES" "$STUB/bin" "$STUB/home"

  TREE="$STUB/tree"
  mkdir -p "$TREE/scripts"
  local f
  for f in linux-setup-ui.sh init_scripts.sh print_messages.sh detect_script_permissions.sh detect_os.sh common.sh; do
    cp -a "$REPO_ROOT/scripts/$f" "$TREE/scripts/$f"
  done
  cp -a "$REPO_ROOT/backend" "$TREE/backend"

  # The TUI reads JSON with the real jq; without it the TUI would ask to
  # install it at its start.
  command -v jq >/dev/null
  REAL_PYTHON3="$(command -v python3)"
  export REAL_PYTHON3

  # The stand-in for provision-security.sh. In plan mode it writes a plan of
  # one action for the profile it is given to $LS_PLAN_OUT, where the CLI's
  # plan reads it, and exits 0, or prints a line on standard error and exits
  # with $STUB_PLAN_EXIT when that is not 0. In any other mode it prints a
  # line in colour as the script's log() does and a line on standard error;
  # when $STUB_EXIT is 0 it then names its report and its JSON as the script
  # does at its end, and it exits with $STUB_EXIT.
  cat > "$TREE/scripts/provision-security.sh" <<'EOF'
#!/usr/bin/env bash
{ printf 'provision-security.sh'; printf ' [%s]' "$@"; printf '\n'; } >> "$STUB_CALLS"
if [ "${1:-}" = plan ]; then
  if [ "$STUB_PLAN_EXIT" -ne 0 ]; then
    echo "stand-in: the plan failed" >&2
    exit "$STUB_PLAN_EXIT"
  fi
  printf '{"mode": "plan", "profile": "%s", "actions": [{"type": "config", "target": "/etc/stand-in.conf", "action": "create"}]}\n' "${3:-desktop}" > "$LS_PLAN_OUT"
  exit 0
fi
printf '\033[1;34m== %s\033[0m\n' "stand-in: running $1"
echo "stand-in: a line on standard error" >&2
if [ "$STUB_EXIT" -eq 0 ]; then
  printf '\033[1;34m== %s\033[0m\n' "Report: /home/stand-in/linux-setup-report/latest.md"
  printf '\033[1;34m== %s\033[0m\n' "JSON:   /var/log/linux-setup/provision-security_2026-12-24_120000.json"
fi
exit "$STUB_EXIT"
EOF
  chmod +x "$TREE/scripts/provision-security.sh"

  # whiptail(1) prints the chosen menu tag or the typed text on stderr and
  # answers a yes/no box with its exit status. The stand-in keeps a copy of
  # the file a text box shows, numbered in call order. A menu, an input box
  # or a yes/no box takes the next line of $STUB_ANSWERS: a menu and an
  # input box print it, a yes/no box returns 0 for "yes" and 1 for anything
  # else. Without an answer left they return 1, as Cancel and No do. Any
  # other box returns 0.
  cat > "$STUB/bin/whiptail" <<'EOF'
#!/usr/bin/env bash
{ printf 'whiptail'; printf ' [%s]' "$@"; printf '\n'; } >> "$STUB_CALLS"
kind=""
prev=""
for arg in "$@"; do
  case "$arg" in
    --menu | --inputbox) kind=ask ;;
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
  cat > "$STUB/bin/python3" <<'EOF'
#!/usr/bin/env bash
{ printf 'python3'; printf ' [%s]' "$@"; printf '\n'; } >> "$STUB_CALLS"
exec "$REAL_PYTHON3" "$@"
EOF
  chmod +x "$STUB/bin/whiptail" "$STUB/bin/sudo" "$STUB/bin/python3"
}

tui_teardown() {
  rm -rf "$STUB"
}

# tui_cli_stand_in: replace the CLI in the copy (backend/linux_setup_cli.py)
# with a stand-in, for the commands that need root (latest, fix). It logs
# its arguments as "cli [arg]...", prints what $STUB/cli/<command>.out and
# .err hold and exits with .rc (0 without). The rest of the backend stays
# the real one.
tui_cli_stand_in() {
  mkdir -p "$STUB/cli"
  cat > "$TREE/backend/linux_setup_cli.py" <<'EOF'
import os
import sys

with open(os.environ["STUB_CALLS"], "a", encoding="utf-8") as log:
    log.write("cli" + "".join(f" [{a}]" for a in sys.argv[1:]) + "\n")
base = os.path.join(os.environ["STUB"], "cli", sys.argv[1] if len(sys.argv) > 1 else "")
for suffix, stream in ((".out", sys.stdout), (".err", sys.stderr)):
    if os.path.exists(base + suffix):
        with open(base + suffix, encoding="utf-8") as f:
            stream.write(f.read())
rc = 0
if os.path.exists(base + ".rc"):
    with open(base + ".rc", encoding="utf-8") as f:
        rc = int(f.read())
sys.exit(rc)
EOF
}

# run_tui <answer>...: start the TUI copy; the answers go, in order, to the
# menus, input boxes and yes/no boxes it shows. At the next menu without an
# answer the TUI ends, as on Cancel.
run_tui() {
  printf '%s\n' "$@" > "$STUB_ANSWERS"
  run env HOME="$STUB/home" PATH="$STUB/bin:$PATH" bash "$TREE/scripts/linux-setup-ui.sh"
}

# box_title <n>: the title of the n-th text box (counted from 0).
box_title() {
  grep -F -- '[--textbox]' "$STUB_CALLS" | sed -n "$(($1 + 1))p" | sed -E 's/^whiptail \[--title\] \[([^]]*)\].*/\1/'
}
