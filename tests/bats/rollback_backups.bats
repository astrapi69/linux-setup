#!/usr/bin/env bats
# Tests for issue #70: config backups and rollback.
# TDD: written before the implementation. Uses fixture dirs (LS_BACKUP_DIR)
# so most tests run without root; stubbed sshd/systemctl via PATH.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  FIXTURE="$(mktemp -d)"
  BACKUPS="$FIXTURE/backups"
  STUB="$FIXTURE/bin"
  # The runtime directory sshd -t needs is there, so a restore of
  # sshd_config creates none (ensure_sshd_runtime_dir, common.sh).
  RUNDIR="$FIXTURE/run/sshd"
  mkdir -p "$STUB" "$RUNDIR"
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

@test "two backups of one file in one second are two files, the first keeps its name" {
  same_second
  local content expected
  for content in first second third; do
    printf '%s\n' "$content" > "$FIXTURE/conf"
    PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" run backup_config "$FIXTURE/conf"
    [ "$status" -eq 0 ]
    case "$content" in
      first) expected="conf_2026-01-01_000000" ;;
      second) expected="conf_2026-01-01_000000.1" ;;
      third) expected="conf_2026-01-01_000000.2" ;;
    esac
    [ "$output" = "$BACKUPS/$expected" ]
    is_backup_of "$expected" "$FIXTURE/conf"
  done
  # Nothing else is left in the directory, no temporary file either.
  [ "$(ls -A "$BACKUPS" | tr '\n' ' ')" = "conf_2026-01-01_000000 conf_2026-01-01_000000.1 conf_2026-01-01_000000.2 " ]
  [ "$(cat "$BACKUPS/conf_2026-01-01_000000")" = "first" ]
  [ "$(cat "$BACKUPS/conf_2026-01-01_000000.1")" = "second" ]
  [ "$(cat "$BACKUPS/conf_2026-01-01_000000.2")" = "third" ]
}

@test "backup_config never overwrites a backup that exists" {
  same_second
  mkdir -p "$BACKUPS"
  printf 'kept\n' > "$BACKUPS/conf_2026-01-01_000000"
  mkdir "$BACKUPS/conf_2026-01-01_000000.1"
  ln -s "$FIXTURE/elsewhere" "$BACKUPS/conf_2026-01-01_000000.2"
  printf 'new\n' > "$FIXTURE/conf"
  PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" run backup_config "$FIXTURE/conf"
  [ "$status" -eq 0 ]
  [ "$output" = "$BACKUPS/conf_2026-01-01_000000.3" ]
  [ "$(cat "$BACKUPS/conf_2026-01-01_000000")" = "kept" ]
  [ -d "$BACKUPS/conf_2026-01-01_000000.1" ]
  [ -z "$(ls -A "$BACKUPS/conf_2026-01-01_000000.1")" ]
  [ -L "$BACKUPS/conf_2026-01-01_000000.2" ]
  [ ! -e "$FIXTURE/elsewhere" ]
  [ "$(cat "$BACKUPS/conf_2026-01-01_000000.3")" = "new" ]
}

@test "backups of one file name by runs that overlap in one second are one file each" {
  same_second
  local i
  for i in 0 1 2 3 4 5 6 7 8 9; do
    mkdir -p "$FIXTURE/run$i"
    printf '%s\n' "$i" > "$FIXTURE/run$i/conf"
  done
  for i in 0 1 2 3 4 5 6 7 8 9; do
    PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" backup_config "$FIXTURE/run$i/conf" > "$FIXTURE/out$i" &
  done
  wait
  [ "$(ls -A "$BACKUPS" | wc -l)" -eq 10 ]
  [ "$(cat "$BACKUPS"/conf_2026-01-01_000000* | sort | tr '\n' ' ')" = "0 1 2 3 4 5 6 7 8 9 " ]
  [ "$(cat "$FIXTURE"/out* | sort -u | wc -l)" -eq 10 ]
  for i in 0 1 2 3 4 5 6 7 8 9; do
    [ "$(cat "$(cat "$FIXTURE/out$i")")" = "$i" ]
  done
}

@test "a backup that cannot be copied leaves nothing in the backup directory" {
  [ "$(id -u)" -ne 0 ] || skip "root reads a file of mode 0000"
  printf 'secret\n' > "$FIXTURE/conf"
  chmod 0000 "$FIXTURE/conf"
  LS_BACKUP_DIR="$BACKUPS" run backup_config "$FIXTURE/conf"
  [ "$status" -ne 0 ]
  [ -z "$(ls -A "$BACKUPS")" ]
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
  run env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" LS_RESTORE_ROOT="$FIXTURE" \
    LS_SSHD_RUNTIME_DIR="$RUNDIR" bash "$REPO_ROOT/scripts/rollback.sh" \
    --restore sshd_config_2026-01-01_000000 "$FIXTURE/etc/ssh/sshd_config"
  [ "$status" -eq 1 ]
  run cat "$FIXTURE/etc/ssh/sshd_config"
  [ "$output" = "current-good" ]
}

@test "rollback.sh reloads the SSH unit after a successful sshd_config restore" {
  mkdir -p "$BACKUPS" "$FIXTURE/etc/ssh"
  printf 'good\n' > "$BACKUPS/sshd_config_2026-01-01_000000"
  printf 'old\n' > "$FIXTURE/etc/ssh/sshd_config"
  run env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" LS_RESTORE_ROOT="$FIXTURE" \
    LS_SSHD_RUNTIME_DIR="$RUNDIR" bash "$REPO_ROOT/scripts/rollback.sh" \
    --restore sshd_config_2026-01-01_000000 "$FIXTURE/etc/ssh/sshd_config"
  [ "$status" -eq 0 ]
  # The stub systemctl says every unit runs, so ssh.service is reloaded.
  grep -qx "systemctl reload ssh.service" "$CALLS"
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
