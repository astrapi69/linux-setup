#!/usr/bin/env bats
# Tests for issue #70: config backups and rollback.
# TDD: written before the implementation. Uses fixture dirs (LS_BACKUP_DIR)
# so most tests run without root; stubbed sshd/systemctl via PATH.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  FIXTURE="$(mktemp -d)"
  BACKUPS="$FIXTURE/backups"
  STUB="$FIXTURE/bin"
  mkdir -p "$STUB"
  CALLS="$FIXTURE/calls.log"
  : > "$CALLS"
  printf '#!/usr/bin/env bash\necho "systemctl $*" >> "%s"\nexit 0\n' "$CALLS" > "$STUB/systemctl"
  chmod +x "$STUB/systemctl"
  printf '#!/usr/bin/env bash\necho "sshd $*" >> "%s"\nexit 0\n' "$CALLS" > "$STUB/sshd"
  chmod +x "$STUB/sshd"
  source "$REPO_ROOT/scripts/common.sh"
}

teardown() {
  rm -rf "$FIXTURE"
}

@test "backup_config copies an existing file into the backup dir" {
  printf 'original\n' > "$FIXTURE/sshd_config"
  LS_BACKUP_DIR="$BACKUPS" run backup_config "$FIXTURE/sshd_config"
  [ "$status" -eq 0 ]
  [ -d "$BACKUPS" ]
  local copies
  copies="$(ls "$BACKUPS" | grep -c '^sshd_config_')"
  [ "$copies" -eq 1 ]
  run cat "$BACKUPS"/sshd_config_*
  [ "$output" = "original" ]
}

@test "backup_config prints the created backup path" {
  printf 'x\n' > "$FIXTURE/conf"
  LS_BACKUP_DIR="$BACKUPS" run backup_config "$FIXTURE/conf"
  [ "$status" -eq 0 ]
  [[ "$output" == "$BACKUPS/conf_"* ]]
  [ -f "$output" ]
}

@test "backup_config skips missing files silently" {
  LS_BACKUP_DIR="$BACKUPS" run backup_config "$FIXTURE/does-not-exist"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# A date that gives every call the same second, 2026-01-01 00:00:00.
same_second() {
  printf '#!/usr/bin/env bash\necho 2026-01-01_000000\n' > "$STUB/date"
  chmod +x "$STUB/date"
}

@test "PIN: two backups of one file in one second leave one file, the second copy" {
  same_second
  printf 'first\n' > "$FIXTURE/conf"
  PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" run backup_config "$FIXTURE/conf"
  [ "$status" -eq 0 ]
  [ "$output" = "$BACKUPS/conf_2026-01-01_000000" ]
  printf 'second\n' > "$FIXTURE/conf"
  PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" run backup_config "$FIXTURE/conf"
  [ "$status" -eq 0 ]
  [ "$output" = "$BACKUPS/conf_2026-01-01_000000" ]
  [ "$(ls -A "$BACKUPS")" = "conf_2026-01-01_000000" ]
  [ "$(cat "$BACKUPS/conf_2026-01-01_000000")" = "second" ]
}

@test "rollback.sh --list shows available backups" {
  mkdir -p "$BACKUPS"
  printf 'a\n' > "$BACKUPS/sshd_config_2026-01-01_000000"
  run env LS_BACKUP_DIR="$BACKUPS" bash "$REPO_ROOT/scripts/rollback.sh" --list
  [ "$status" -eq 0 ]
  [[ "$output" == *"sshd_config_2026-01-01_000000"* ]]
}

@test "rollback.sh --restore restores the target content" {
  mkdir -p "$BACKUPS" "$FIXTURE/etc/apt/apt.conf.d"
  printf 'good\n' > "$BACKUPS/20auto-upgrades_2026-01-01_000000"
  printf 'broken\n' > "$FIXTURE/etc/apt/apt.conf.d/20auto-upgrades"
  run env LS_BACKUP_DIR="$BACKUPS" LS_RESTORE_ROOT="$FIXTURE" bash "$REPO_ROOT/scripts/rollback.sh" \
    --restore 20auto-upgrades_2026-01-01_000000 "$FIXTURE/etc/apt/apt.conf.d/20auto-upgrades"
  [ "$status" -eq 0 ]
  run cat "$FIXTURE/etc/apt/apt.conf.d/20auto-upgrades"
  [ "$output" = "good" ]
}

@test "rollback.sh validates sshd_config and reverts on failed validation" {
  mkdir -p "$BACKUPS" "$FIXTURE/etc/ssh"
  printf 'bad-backup\n' > "$BACKUPS/sshd_config_2026-01-01_000000"
  printf 'current-good\n' > "$FIXTURE/etc/ssh/sshd_config"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$STUB/sshd"
  chmod +x "$STUB/sshd"
  run env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" LS_RESTORE_ROOT="$FIXTURE" bash "$REPO_ROOT/scripts/rollback.sh" \
    --restore sshd_config_2026-01-01_000000 "$FIXTURE/etc/ssh/sshd_config"
  [ "$status" -eq 1 ]
  run cat "$FIXTURE/etc/ssh/sshd_config"
  [ "$output" = "current-good" ]
}

@test "rollback.sh reloads sshd after a successful sshd_config restore" {
  mkdir -p "$BACKUPS" "$FIXTURE/etc/ssh"
  printf 'good\n' > "$BACKUPS/sshd_config_2026-01-01_000000"
  printf 'old\n' > "$FIXTURE/etc/ssh/sshd_config"
  run env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" LS_RESTORE_ROOT="$FIXTURE" bash "$REPO_ROOT/scripts/rollback.sh" \
    --restore sshd_config_2026-01-01_000000 "$FIXTURE/etc/ssh/sshd_config"
  [ "$status" -eq 0 ]
  grep -q "systemctl reload sshd" "$CALLS"
}

@test "provision SSH fix uses the backup helper" {
  run grep -c "backup_config" "$REPO_ROOT/scripts/provision-security.sh"
  [ "$output" -ge 1 ]
}

@test "wiki rollback page describes the implemented behavior" {
  run grep -q "Not implemented yet" "$REPO_ROOT/docs/wiki/Rollback-&-Recovery.md"
  [ "$status" -eq 1 ]
  grep -q "rollback.sh" "$REPO_ROOT/docs/wiki/Rollback-&-Recovery.md"
}
