#!/usr/bin/env bats
# rollback.sh --restore must apply what it restored: a copied sysctl drop-in
# does nothing until `sysctl --system` (sysctl(8)), a fail2ban jail file
# until fail2ban reloads its configuration (fail2ban-client(1) reload), audit
# rules until `augenrules --load` (augenrules(8)). A failed apply step is an
# error, but the restored file stays.
# Uses fixture directories and stubs only, so it needs no root. The apply
# step is chosen by the target's path below sysctl.d, fail2ban/jail.d or
# audit/rules.d, so a fixture tree can stand in for /etc: LS_RESTORE_ROOT
# puts it in front of the files a restore may write.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  FIXTURE="$(mktemp -d)"
  BACKUPS="$FIXTURE/backups"
  STUB="$FIXTURE/bin"
  CALLS="$FIXTURE/calls.log"
  mkdir -p "$STUB" "$BACKUPS"
  : > "$CALLS"
  # Each stub logs its call and the content of the file it is told to apply
  # at that moment ($TARGET_FILE), so the order "copy, then apply" shows.
  local cmd
  for cmd in sysctl fail2ban-client augenrules systemctl sshd; do
    cat > "$STUB/$cmd" <<EOF
#!/usr/bin/env bash
echo "$cmd \$* [target=\$(cat "\$TARGET_FILE" 2>/dev/null || echo none)]" >> "$CALLS"
if [ -f "$FIXTURE/$cmd.fails" ]; then
  echo "$cmd: failed on request" >&2
  exit 1
fi
exit 0
EOF
    chmod +x "$STUB/$cmd"
  done
}

teardown() {
  rm -rf "$FIXTURE"
}

# restore <backup-name> <target-path>: a good backup, a broken target.
restore() {
  local name="$1" target="$2"
  mkdir -p "$(dirname "$target")"
  printf 'good\n' > "$BACKUPS/$name"
  printf 'broken\n' > "$target"
  TARGET_FILE="$target"
  run env PATH="$STUB:$PATH" TARGET_FILE="$target" LS_BACKUP_DIR="$BACKUPS" \
    LS_RESTORE_ROOT="$FIXTURE" \
    bash "$REPO_ROOT/scripts/rollback.sh" --restore "$name" "$target"
}

@test "restoring the sysctl drop-in runs sysctl --system after the copy" {
  restore 99-linux-setup.conf_2026-01-01_000000 "$FIXTURE/etc/sysctl.d/99-linux-setup.conf"
  [ "$status" -eq 0 ]
  run cat "$FIXTURE/etc/sysctl.d/99-linux-setup.conf"
  [ "$output" = "good" ]
  run cat "$CALLS"
  [ "$output" = "sysctl --system [target=good]" ]
}

@test "restoring the fail2ban jail reloads fail2ban after the copy" {
  restore linux-setup.local_2026-01-01_000000 "$FIXTURE/etc/fail2ban/jail.d/linux-setup.local"
  [ "$status" -eq 0 ]
  run cat "$CALLS"
  [ "$output" = "fail2ban-client reload [target=good]" ]
}

@test "restoring the audit rules runs augenrules --load after the copy" {
  restore linux-setup.rules_2026-01-01_000000 "$FIXTURE/etc/audit/rules.d/linux-setup.rules"
  [ "$status" -eq 0 ]
  run cat "$CALLS"
  [ "$output" = "augenrules --load [target=good]" ]
}

@test "a restore says which command it applied" {
  restore 99-linux-setup.conf_2026-01-01_000000 "$FIXTURE/etc/sysctl.d/99-linux-setup.conf"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Applied: sysctl --system"* ]]
  [[ "$output" == *"Restored "* ]]
}

# A failed apply step: exit non-zero, stderr says so and that the file stays,
# the restored file is not reverted.
@test "a failed apply step fails the restore and leaves the restored file: sysctl" {
  : > "$FIXTURE/sysctl.fails"
  restore 99-linux-setup.conf_2026-01-01_000000 "$FIXTURE/etc/sysctl.d/99-linux-setup.conf"
  [ "$status" -ne 0 ]
  [[ "$output" == *"left in place"* ]]
  run cat "$FIXTURE/etc/sysctl.d/99-linux-setup.conf"
  [ "$output" = "good" ]
}

@test "a failed apply step fails the restore and leaves the restored file: fail2ban" {
  : > "$FIXTURE/fail2ban-client.fails"
  restore linux-setup.local_2026-01-01_000000 "$FIXTURE/etc/fail2ban/jail.d/linux-setup.local"
  [ "$status" -ne 0 ]
  [[ "$output" == *"left in place"* ]]
  run cat "$FIXTURE/etc/fail2ban/jail.d/linux-setup.local"
  [ "$output" = "good" ]
}

@test "a failed apply step fails the restore and leaves the restored file: audit" {
  : > "$FIXTURE/augenrules.fails"
  restore linux-setup.rules_2026-01-01_000000 "$FIXTURE/etc/audit/rules.d/linux-setup.rules"
  [ "$status" -ne 0 ]
  [[ "$output" == *"left in place"* ]]
  run cat "$FIXTURE/etc/audit/rules.d/linux-setup.rules"
  [ "$output" = "good" ]
}

@test "a target without a known apply step is restored and nothing is applied" {
  restore 20auto-upgrades_2026-01-01_000000 "$FIXTURE/etc/apt/apt.conf.d/20auto-upgrades"
  [ "$status" -eq 0 ]
  run cat "$FIXTURE/etc/apt/apt.conf.d/20auto-upgrades"
  [ "$output" = "good" ]
  [ ! -s "$CALLS" ]
}

@test "the sysctl drop-in under another name is not applied" {
  restore other.conf_2026-01-01_000000 "$FIXTURE/etc/sysctl.d/50-other.conf"
  [ "$status" -eq 2 ]
  [ ! -s "$CALLS" ]
}

@test "an sshd_config restore still validates and reloads sshd and applies nothing else" {
  restore sshd_config_2026-01-01_000000 "$FIXTURE/etc/ssh/sshd_config"
  [ "$status" -eq 0 ]
  run cat "$CALLS"
  [ "${lines[0]}" = "sshd -t [target=good]" ]
  [ "${lines[1]}" = "systemctl reload sshd [target=good]" ]
  [ "${#lines[@]}" -eq 2 ]
}
