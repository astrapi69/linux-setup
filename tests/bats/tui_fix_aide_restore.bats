#!/usr/bin/env bats
# The TUI's backup entry (scripts/linux-setup-ui.sh, roadmap #79 goal 3),
# as it is today: rollback lists the config backups through rollback.sh
# --list as the user who runs the TUI, and the menu sends a restore to the
# CLI.
#
# The tests drive a copy of the TUI with stand-ins (tui_stubs.bash);
# rollback.sh is a stand-in.

load tui_stubs

setup() {
  tui_setup

  # The stand-in for rollback.sh logs its arguments. --list prints
  # $STUB/backups.list.
  cat > "$TREE/scripts/rollback.sh" <<'EOF'
#!/usr/bin/env bash
{ printf 'rollback.sh'; printf ' [%s]' "$@"; printf '\n'; } >> "$STUB_CALLS"
case "$1" in
  --list) cat -- "$STUB/backups.list" ;;
esac
EOF
  chmod +x "$TREE/scripts/rollback.sh"
  : > "$STUB/backups.list"
}

teardown() {
  tui_teardown
}

@test "pinned: the menu sends a restore to the CLI" {
  run_tui
  [ "$status" -eq 0 ]
  head -n 1 "$STUB_CALLS" | grep -qF '[rollback] [List config backups (restore via CLI)]'
}

@test "pinned: rollback lists the backups through rollback.sh --list, not as root" {
  printf 'sshd_config_2026-01-01_070000\n' > "$STUB/backups.list"
  run_tui rollback
  [ "$status" -eq 0 ]
  grep -qxF "rollback.sh [--list]" "$STUB_CALLS"
  run grep -q '^sudo ' "$STUB_CALLS"
  [ "$status" -ne 0 ]
}
