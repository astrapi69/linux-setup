#!/usr/bin/env bats
# A restore copies a backup of linux-setup back onto the file it was taken
# from, and nothing else. rollback.sh --restore takes the backup by its name
# as --list prints it (a regular file directly in the backup directory, not
# a link) and as the target one of the files linux-setup backs up; the
# backup must be one of that file. A refused restore copies nothing, says
# why in one line on stderr and exits 2.
# Fixture directories and stubs only, no root: LS_BACKUP_DIR moves the
# backup directory, LS_RESTORE_ROOT stands in for / in front of each listed
# file. MARKER is a file outside both that no restore may read or write.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  FIXTURE="$(mktemp -d)"
  ROOT="$FIXTURE/root"
  BACKUPS="$FIXTURE/backups"
  STUB="$FIXTURE/bin"
  CALLS="$FIXTURE/calls.log"
  ERR="$FIXTURE/stderr"
  MARKER="$FIXTURE/marker"
  ELSEWHERE="$FIXTURE/elsewhere"
  AUTO="$ROOT/etc/apt/apt.conf.d/20auto-upgrades"
  SSHD="$ROOT/etc/ssh/sshd_config"
  # The runtime directory sshd -t needs is there, so a restore of an SSH
  # file creates none (ensure_sshd_runtime_dir, common.sh).
  RUNDIR="$FIXTURE/run/sshd"
  mkdir -p "$STUB" "$RUNDIR"
  local cmd
  for cmd in sshd systemctl sysctl fail2ban-client augenrules; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$cmd" "$CALLS" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
}

teardown() {
  rm -rf "$FIXTURE"
}

# A fresh fixture before every case: two listed files with their current
# content, one backup of each, the marker, no calls, no stderr.
fresh() {
  rm -rf "$ROOT" "$BACKUPS" "$ELSEWHERE"
  mkdir -p "$(dirname -- "$AUTO")" "$(dirname -- "$SSHD")" "$BACKUPS"
  printf 'current\n' > "$AUTO"
  printf 'current\n' > "$SSHD"
  printf 'from-backup\n' > "$BACKUPS/20auto-upgrades_2026-01-01_000000"
  printf 'from-backup\n' > "$BACKUPS/sshd_config_2026-01-01_000000"
  printf 'marker\n' > "$MARKER"
  : > "$CALLS"
  : > "$ERR"
}

# restore <backup> <target>: rollback.sh --restore, stdout in $output and
# stderr in $ERR. It starts in the backup directory, so that a bare name is
# the same file whether it is read from there or from the working directory.
restore() {
  run bash -c 'cd -- "$1" && exec "${@:3}" 2>"$2"' _ "$BACKUPS" "$ERR" \
    env PATH="$STUB:$PATH" LS_BACKUP_DIR="$BACKUPS" LS_RESTORE_ROOT="$ROOT" \
    LS_SSHD_RUNTIME_DIR="$RUNDIR" \
    bash "$REPO_ROOT/scripts/rollback.sh" --restore "$1" "$2"
}

@test "a backup is restored onto the file it was taken from and applied as before" {
  local entry file apply name
  # <listed file>|<the calls of the apply step, each followed by a comma>
  for entry in \
    "/etc/ssh/sshd_config|sshd -t,systemctl is-active --quiet ssh.service,systemctl reload ssh.service," \
    "/etc/ssh/sshd_config.d/00-linux-setup.conf|sshd -t,systemctl is-active --quiet ssh.service,systemctl reload ssh.service," \
    "/etc/sysctl.d/99-linux-setup.conf|sysctl --system," \
    "/etc/fail2ban/jail.d/linux-setup.local|fail2ban-client reload," \
    "/etc/audit/rules.d/linux-setup.rules|augenrules --load," \
    "/etc/apt/apt.conf.d/20auto-upgrades|" \
    "/etc/linux-setup/security.env|" \
    "/etc/systemd/system/security-check.timer.d/override.conf|systemctl daemon-reload,systemctl try-restart security-check.timer," \
    "/etc/ufw/sysctl.conf|" \
    "/etc/ufw/ufw.conf|" \
    "/etc/default/ufw|" \
    "/etc/ufw/user.rules|" \
    "/etc/ufw/user6.rules|" \
    "/etc/falco/falco_rules.local.yaml|" \
    "/etc/aide/aide.conf|" \
    "/etc/systemd/system/linux-setup-audit.timer|" \
    "/etc/systemd/system/linux-setup-audit.service|" \
    "/usr/bin/linux-setup-backend|" \
    "/usr/bin/linux-setupd|"; do
    file="${entry%%|*}"
    apply="${entry#*|}"
    name="$(basename -- "$file")_2026-01-01_000000"
    echo "case: $file"
    fresh
    mkdir -p "$(dirname -- "$ROOT$file")"
    printf 'current\n' > "$ROOT$file"
    printf 'from-backup\n' > "$BACKUPS/$name"
    restore "$name" "$ROOT$file"
    [ "$status" -eq 0 ]
    [ "$(cat "$ROOT$file")" = "from-backup" ]
    [ "$(tr '\n' ',' < "$CALLS")" = "$apply" ]
  done
}

@test "a backup is restored onto the file it was taken from when that file is missing" {
  fresh
  rm -f "$AUTO"
  restore 20auto-upgrades_2026-01-01_000000 "$AUTO"
  [ "$status" -eq 0 ]
  [ "$(cat "$AUTO")" = "from-backup" ]
}

@test "the second and later backup of one second is restored onto the file it was taken from" {
  local entry name target apply
  # <backup name>|<target>|<the calls of the apply step, each followed by a comma>
  for entry in \
    "20auto-upgrades_2026-01-01_000000.1|$AUTO|" \
    "20auto-upgrades_2026-01-01_000000.12|$AUTO|" \
    "sshd_config_2026-01-01_000000.1|$SSHD|sshd -t,systemctl is-active --quiet ssh.service,systemctl reload ssh.service,"; do
    IFS='|' read -r name target apply <<< "$entry"
    echo "case: $name"
    fresh
    printf 'from-the-numbered-backup\n' > "$BACKUPS/$name"
    restore "$name" "$target"
    [ "$status" -eq 0 ]
    [ "$(cat "$target")" = "from-the-numbered-backup" ]
    [ "$(tr '\n' ',' < "$CALLS")" = "$apply" ]
    # The backup without a number, of the same second, is left as it was.
    [ "$(cat "$BACKUPS/${name%.*}")" = "from-backup" ]
  done
}

# Nothing was written: the marker, the other listed file and the place
# outside the list are as fresh left them, no apply step ran, and the
# target is still the file, or in the case of a link the link, it was.
nothing_written() {
  [ "$(cat "$MARKER")" = "marker" ]
  [ "$(cat "$SSHD")" = "current" ]
  [ ! -e "$ELSEWHERE" ]
  [ ! -s "$CALLS" ]
  if [ "$1" = "a target that is a link" ]; then
    [ -L "$AUTO" ]
    [ "$(readlink -- "$AUTO")" = "$MARKER" ]
  else
    [ ! -L "$AUTO" ]
    [ "$(cat "$AUTO")" = "current" ]
  fi
}

@test "a restore copies nothing for a backup or a target that do not belong together" {
  local entry name backup target reason
  local by_name="a backup is given by its name as --list prints it"
  local not_listed="the target is not one of the files linux-setup backs up"
  local not_its="the backup was not taken of /etc/apt/apt.conf.d/20auto-upgrades"
  # <case>|<backup argument>|<target argument>|<reason on stderr>
  for entry in \
    "a backup given as a path into the backup directory|$BACKUPS/20auto-upgrades_2026-01-01_000000|$AUTO|$by_name" \
    "a backup given as a path to another file|$MARKER|$AUTO|$by_name" \
    "a backup name that leaves the backup directory|../marker|$AUTO|$by_name" \
    "a backup name that is a link in the backup directory|20auto-upgrades_2026-01-02_000000|$AUTO|the backup is a link" \
    "a backup name that starts with a dash|-20auto-upgrades_2026-01-01_000000|$AUTO|$by_name" \
    "an empty backup name||$AUTO|$by_name" \
    "the backup name .|.|$AUTO|$by_name" \
    "the backup name ..|..|$AUTO|$by_name" \
    "a backup name that does not exist|20auto-upgrades_2026-01-03_000000|$AUTO|no such backup in $BACKUPS" \
    "a backup whose name only begins like one of the target|20auto-upgrades_2026-01-01_000000.bak|$AUTO|$not_its" \
    "a backup name with the number 0 after the stamp|20auto-upgrades_2026-01-01_000000.0|$AUTO|$not_its" \
    "a backup name with a leading zero in the number|20auto-upgrades_2026-01-01_000000.01|$AUTO|$not_its" \
    "a backup name with a dot and no number|20auto-upgrades_2026-01-01_000000.|$AUTO|$not_its" \
    "a backup name with a number and a letter|20auto-upgrades_2026-01-01_000000.1a|$AUTO|$not_its" \
    "a backup name with the number after an underscore|20auto-upgrades_2026-01-01_000000_1|$AUTO|$not_its" \
    "a backup of one listed file onto another|sshd_config_2026-01-01_000000|$AUTO|$not_its" \
    "a target outside the list|20auto-upgrades_2026-01-01_000000|$MARKER|$not_listed" \
    "a target outside the list that does not exist yet|20auto-upgrades_2026-01-01_000000|$ELSEWHERE|$not_listed" \
    "a listed target written with a dot segment|20auto-upgrades_2026-01-01_000000|$ROOT/etc/apt/./apt.conf.d/20auto-upgrades|$not_listed" \
    "a target that is a link|20auto-upgrades_2026-01-01_000000|$AUTO|the target is a link"; do
    IFS='|' read -r name backup target reason <<< "$entry"
    echo "case: $name"
    fresh
    case "$name" in
      "a backup name that is a link in the backup directory")
        ln -s "$MARKER" "$BACKUPS/20auto-upgrades_2026-01-02_000000"
        ;;
      "a backup name that starts with a dash")
        printf 'from-backup\n' > "$BACKUPS/-20auto-upgrades_2026-01-01_000000"
        ;;
      "a backup whose name only begins like one of the target")
        printf 'from-backup\n' > "$BACKUPS/20auto-upgrades_2026-01-01_000000.bak"
        ;;
      "a target that is a link")
        rm -f "$AUTO"
        ln -s "$MARKER" "$AUTO"
        ;;
    esac
    restore "$backup" "$target"
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    cat "$ERR"
    [ "$(wc -l < "$ERR")" -eq 1 ]
    [[ "$(cat "$ERR")" == "Restore refused: $reason ("* ]]
    nothing_written "$name"
  done
}
