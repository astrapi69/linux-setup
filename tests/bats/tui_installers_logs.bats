#!/usr/bin/env bats
# The TUI's single-component installers and its daily report viewer
# (scripts/linux-setup-ui.sh). The menu runs each installer through bash, so
# a file is all it needs; git keeps most of them as mode 100644. The Logs
# menu shows the report the daily security check writes
# (security/systemd/security-check.service, daily at 07:00).
#
# The tests drive a copy of the TUI whose installers are stand-ins, with
# stand-ins for whiptail, sudo, apt-get and jq first in PATH and a call log;
# nothing runs as root and nothing is written outside $STUB.

# The installer of each entry of the single-component menu. Global: bats
# reads this file inside a function.
declare -gA INSTALLER=(
  [jq]=install-jq.sh
  [ufw]=install-ufw.sh
  [fail2ban]=install-fail2ban.sh
  [chkrootkit]=install-chkrootkit.sh
  [rkhunter]=install-rootkit-rkhunter.sh
  [lynis]=install-lynis.sh
  [falco]=install-falco.sh
  [auditd]=install-auditd.sh
  [mailutils]=install-mailutils.sh
)

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  TUI="$REPO_ROOT/scripts/linux-setup-ui.sh"
  STUB="$(mktemp -d)"
  export STUB_CALLS="$STUB/calls.log"
  export STUB_ANSWERS="$STUB/answers"
  : > "$STUB_CALLS"
  : > "$STUB_ANSWERS"
  mkdir -p "$STUB/bin"

  # The TUI and the scripts it sources and starts when it starts
  # (init_scripts.sh), copied with their modes.
  TREE="$STUB/tree"
  mkdir -p "$TREE/scripts"
  local f
  for f in linux-setup-ui.sh init_scripts.sh print_messages.sh detect_script_permissions.sh detect_os.sh; do
    cp -a "$REPO_ROOT/scripts/$f" "$TREE/scripts/$f"
  done

  # whiptail(1) prints the chosen menu tag on stderr and answers a yes/no box
  # with its exit status. The stand-in logs every call with one [field] per
  # argument. A menu or a yes/no box takes the next line of $STUB_ANSWERS: a
  # menu prints it, a yes/no box returns 0 for "yes" and 1 for anything
  # else. Without an answer left both return 1, as Cancel and No do. Any
  # other box returns 0.
  cat > "$STUB/bin/whiptail" <<'EOF'
#!/usr/bin/env bash
{ printf 'whiptail'; printf ' [%s]' "$@"; printf '\n'; } >> "$STUB_CALLS"
kind=""
for arg in "$@"; do
  case "$arg" in
    --menu) kind=menu ;;
    --yesno) kind=yesno ;;
  esac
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
  local tool
  for tool in sudo apt-get; do
    cat > "$STUB/bin/$tool" <<EOF
#!/usr/bin/env bash
{ printf '$tool'; printf ' [%s]' "\$@"; printf '\n'; } >> "\$STUB_CALLS"
EOF
  done
  # The TUI only checks at its start that jq is there.
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/bin/jq"
  chmod +x "$STUB/bin/whiptail" "$STUB/bin/sudo" "$STUB/bin/apt-get" "$STUB/bin/jq"
}

teardown() {
  rm -rf "$STUB"
}

# write_installers <mode>: a stand-in for each installer in the copy, with
# that mode; it logs that it ran.
write_installers() {
  local entry script
  for entry in "${!INSTALLER[@]}"; do
    script="${INSTALLER[$entry]}"
    printf '#!/usr/bin/env bash\necho "%s ran" >> "$STUB_CALLS"\n' "$script" > "$TREE/scripts/$script"
    chmod "$1" "$TREE/scripts/$script"
  done
}

# run_tui <answer>...: start the TUI copy; the answers go, in order, to the
# menus and yes/no boxes it shows. At the next menu without an answer the
# TUI ends, as on Cancel.
run_tui() {
  printf '%s\n' "$@" > "$STUB_ANSWERS"
  run env PATH="$STUB/bin:$PATH" bash "$TREE/scripts/linux-setup-ui.sh"
}

@test "an executable installer of each entry is run through bash and shown by run_cmd" {
  local entry script
  write_installers 0755
  for entry in "${!INSTALLER[@]}"; do
    script="${INSTALLER[$entry]}"
    : > "$STUB_CALLS"
    run_tui single "$entry"
    [ "$status" -eq 0 ] || { echo "$entry: TUI exited $status: $output"; return 1; }
    grep -qxF "$script ran" "$STUB_CALLS" || { echo "$entry: $script did not run"; cat "$STUB_CALLS"; return 1; }
    grep -qF "[--title] [Install $entry] [--msgbox]" "$STUB_CALLS" \
      || { echo "$entry: no box of run_cmd"; cat "$STUB_CALLS"; return 1; }
  done
}

@test "pinned: an installer that is there without the executable bit ends the TUI as missing" {
  local entry script
  write_installers 0644
  for entry in jq ufw fail2ban chkrootkit rkhunter lynis falco auditd; do
    script="${INSTALLER[$entry]}"
    : > "$STUB_CALLS"
    run_tui single "$entry"
    [ "$status" -eq 1 ] || { echo "$entry: TUI exited $status: $output"; return 1; }
    [[ "$output" == *"$script missing"* ]] || { echo "$entry: $output"; return 1; }
    run grep -xF "$script ran" "$STUB_CALLS"
    [ "$status" -ne 0 ] || { echo "$entry: $script ran"; return 1; }
  done
}

@test "pinned: mailutils with an installer that is not executable goes to the package manager" {
  write_installers 0644
  run_tui single mailutils
  [ "$status" -eq 0 ]
  grep -qxF "sudo [apt-get] [update]" "$STUB_CALLS"
  run grep -xF "install-mailutils.sh ran" "$STUB_CALLS"
  [ "$status" -ne 0 ]
}

@test "pinned: without jq the TUI ends when install-jq.sh is there without the executable bit" {
  # A PATH with every program of /usr/bin but jq: the stand-ins first, then
  # links to the rest.
  mkdir -p "$STUB/sysbin"
  local f
  for f in /usr/bin/*; do
    [ "${f##*/}" = jq ] || ln -s "$f" "$STUB/sysbin/${f##*/}"
  done
  rm -f "$STUB/bin/jq"
  write_installers 0644
  printf '%s\n' yes > "$STUB_ANSWERS"
  run env PATH="$STUB/bin:$STUB/sysbin" bash "$TREE/scripts/linux-setup-ui.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"install-jq.sh not found"* ]]
  run grep -xF "install-jq.sh ran" "$STUB_CALLS"
  [ "$status" -ne 0 ]
}

@test "pinned: the Logs menu calls the daily report weekly" {
  run_tui logs back
  [ "$status" -eq 0 ]
  grep -qF '[security_report] [Show last weekly security report (if exists)]' "$STUB_CALLS"
}

@test "pinned: Cancel in the Single, Services or Logs menu ends the TUI with exit code 1" {
  local entry
  for entry in single services logs; do
    : > "$STUB_CALLS"
    # No answer left: the submenu is cancelled.
    run_tui "$entry"
    [ "$status" -eq 1 ] || { echo "$entry: TUI exited $status"; return 1; }
    [ "$(grep -c -F -- '[--menu]' "$STUB_CALLS")" -eq 2 ] || { echo "$entry:"; cat "$STUB_CALLS"; return 1; }
  done
}

@test "pinned: without a report the Logs menu names verify-security.sh, which writes no dated log" {
  grep -qF 'Run the report script:\n  sudo bash /usr/local/lib/linux-setup/scripts/verify-security.sh' "$TUI"
}
