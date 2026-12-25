#!/usr/bin/env bats
# A second harden right after the first.
# AC-2.15: "Idempotent and safe to re-run" (docs/wiki/Quick-Start.md): the
#   second harden exits 0, leaves every file of the first run byte for byte
#   as it was, adds no backup and restarts no service that was running,
#   except the one the wiki documents (linux-setupd.service, restarted by
#   harden since issue #120, docs/wiki/GUI-Dashboard-(Qt).md).
# AC-2.16: docs/wiki/Hardening-Guide.md, line 7 and "What harden skips, and
#   what always runs fresh": each row of the table is one case, measured
#   from the second run's own log and from the process table (drive.py
#   proc-watch samples /proc every 50 ms during the run; a process counts
#   as the run's when it is in the harden process's cgroup), and no scanner
#   runs.
# Three measurements for issue #151, printed into the step summary, with no
# assertion: the wall time of both runs, the files below the trees the
# installed aide.conf watches whose status change time is newer than the
# start of the second run, and whether the second run renewed the AIDE
# baseline and how long that took.

setup_file() {
  load helpers
  acceptance_guard
  acc_init
  # The limit of each case in seconds (bats 1.8.0 and later): a harden
  # (ACC_LIMIT_HARDEN) and the snapshots around it.
  export BATS_TEST_TIMEOUT=2800
}

setup() {
  load helpers
  acceptance_guard
  acc_init
}

# found <program> [<arg>...]: the number of processes of the second run
# that ran <program> with all of the arguments: the processes of the table
# in the cgroup of the harden process itself (state/harden-2.cgroup). A
# process a systemd timer starts meanwhile runs in its unit's cgroup and is
# not the run's: in run 51594919241 the chkrootkit package's own
# chkrootkit.timer, which the first harden's install enabled, started
# chkrootkit while the second harden took the AIDE baseline. The matches
# go to stderr. Fails when the table or the cgroup cannot be read.
found() {
  local program="$1" a args=() out="$ACC_DIR/state/found.txt" cgroup
  shift
  for a in "$@"; do
    args+=("--arg=$a")
  done
  cgroup="$(cat "$ACC_DIR/state/harden-2.cgroup")" || return 1
  [ -n "$cgroup" ] || return 1
  python3 -I "$ACC_DRIVE" proc-find --file "$ACC_DIR/state/proc-2.tsv" --cgroup "$cgroup" \
    --program "$program" "${args[@]}" > "$out" || return 1
  cat -- "$out" >&2
  wc -l < "$out"
}

# elsewhere <program> [<arg>...]: the matches outside the run's cgroup,
# printed for the record; no assertion.
elsewhere() {
  local program="$1" a args=()
  shift
  for a in "$@"; do
    args+=("--arg=$a")
  done
  echo "$program $* outside the run's cgroup:"
  python3 -I "$ACC_DRIVE" proc-find --file "$ACC_DIR/state/proc-2.tsv" \
    --not-cgroup "$(cat "$ACC_DIR/state/harden-2.cgroup")" --program "$program" "${args[@]}"
}

# expect_count <op> <number> <program> [<arg>...]: the count of found
# compared with test(1)'s operator.
expect_count() {
  local op="$1" want="$2" n
  shift 2
  n="$(found "$@")" || return 1
  echo "$* seen $n times in the process table" >&2
  [ "$n" "$op" "$want" ]
}

# log_time <fixed text>: the wall clock of the first line of the second
# run's log that contains the text; nothing when there is none.
log_time() {
  grep -F -m1 -- "$1" "$ACC_DIR/logs/harden-2.log" | awk '{ print $1 }'
}

@test "facts: the second harden right after the first, its process table and the measurements" {
  local rc=0 mark="$RUNNER_TEMP/acceptance-second-harden.mark" stop="$ACC_DIR/state/proc-watch.stop"
  local watcher i t1 t2 trees=() excluded=() line ex keep first
  acc_config_snapshot "$ACC_DIR/state/harden-2-before.sha256"
  acc_services_snapshot "$ACC_DIR/state/services-2-before"
  rm -f -- "$stop" "$ACC_DIR/state/proc-2.tsv"
  python3 -I "$ACC_DRIVE" proc-watch --out "$ACC_DIR/state/proc-2.tsv" --stop "$stop" 3>&- &
  watcher=$!
  for i in $(seq 1 100); do
    if [ -s "$ACC_DIR/state/proc-2.tsv" ]; then break; fi
    sleep 0.1
  done
  [ -s "$ACC_DIR/state/proc-2.tsv" ]
  # The mark for measurement b, right before the second run.
  touch -- "$mark"
  acc_harden "$ACC_DIR/logs/harden-2.log" || rc=$?
  touch -- "$stop"
  wait "$watcher"
  printf '%s\n' "$rc" > "$ACC_DIR/state/harden-2.rc"
  printf '%s\n' "$ACC_RUN_JSON" > "$ACC_DIR/state/harden-2.json.path"
  acc_config_snapshot "$ACC_DIR/state/harden-2-after.sha256"
  acc_services_snapshot "$ACC_DIR/state/services-2-after"

  acc_note "#### Second harden right after the first (issue #151 measurements, no assertion)"
  # a. Wall times.
  acc_note "- a. wall time: first harden $(cat "$ACC_DIR/state/harden-1.seconds") s, second harden $ACC_SECONDS s (exit $rc)"
  # b. Files below the watched trees with a status change after the mark.
  if sudo test -f /etc/aide/aide.conf; then
    sudo cat /etc/aide/aide.conf > "$ACC_DIR/state/aide.conf"
    python3 -I "$ACC_DRIVE" aide-trees --conf "$ACC_DIR/state/aide.conf" > "$ACC_DIR/state/aide-trees.json"
    mapfile -t trees < <(jq -r '.trees[]' "$ACC_DIR/state/aide-trees.json")
    mapfile -t excluded < <(jq -r '.excluded[]' "$ACC_DIR/state/aide-trees.json")
    sudo find "${trees[@]}" -cnewer "$mark" -print 2> "$ACC_DIR/logs/ctime-find.err" | sort -u > "$ACC_DIR/state/ctime-raw.txt" || true
    : > "$ACC_DIR/logs/ctime-newer-second-harden.txt"
    while IFS= read -r line; do
      keep=1
      for ex in "${excluded[@]}"; do
        # shellcheck disable=SC2053
        if [[ "$line" == $ex || "$line" == $ex/* ]]; then keep=0; fi
      done
      if [ "$keep" -eq 1 ]; then printf '%s\n' "$line" >> "$ACC_DIR/logs/ctime-newer-second-harden.txt"; fi
    done < "$ACC_DIR/state/ctime-raw.txt"
    acc_note "- b. watched trees, read from the selection lines of the installed /etc/aide/aide.conf (lines that start with \"/\"; lines that start with \"!\" are left out as AIDE leaves them out; $(jq -r '.directives | length' "$ACC_DIR/state/aide-trees.json") @@ directives not followed): $(jq -r '.trees | join(" ")' "$ACC_DIR/state/aide-trees.json"); find <trees> -cnewer <mark created right before the second run>: $(wc -l < "$ACC_DIR/logs/ctime-newer-second-harden.txt") files"
    acc_note ""
    acc_note "<details><summary>Files (first 300 of $(wc -l < "$ACC_DIR/logs/ctime-newer-second-harden.txt"); the whole list is in the job log)</summary>"
    acc_note ""
    acc_note '```'
    head -n 300 "$ACC_DIR/logs/ctime-newer-second-harden.txt" >> "$ACC_DIR/notes.md"
    acc_note '```'
    acc_note "</details>"
    acc_note ""
  else
    acc_note "- b. no /etc/aide/aide.conf on this machine (profile $ACC_PROFILE)"
  fi
  # c. AIDE baseline renewal in the second run.
  t1="$(log_time 'Taking the AIDE baseline')"
  t2="$(log_time 'AIDE baseline renewed')"
  if [ -n "$t1" ] && [ -n "$t2" ]; then
    acc_note "- c. the second harden renewed the AIDE baseline: yes, $(acc_seconds "$t1" "$t2") s from \"Taking the AIDE baseline\" to \"AIDE baseline renewed\""
  else
    acc_note "- c. the second harden renewed the AIDE baseline: no (\"Taking the AIDE baseline\": ${t1:-absent}, \"AIDE baseline renewed\": ${t2:-absent})"
  fi
  first="$(head -n 1 "$ACC_DIR/state/proc-2.tsv" | cut -f1)"
  # The cgroup of the run: that of the harden process itself.
  python3 -I "$ACC_DRIVE" proc-cgroup --file "$ACC_DIR/state/proc-2.tsv" \
    --contains 'scripts/provision-security.sh harden' > "$ACC_DIR/state/harden-2.cgroup" || true
  acc_note "- process table: $(wc -l < "$ACC_DIR/state/proc-2.tsv") process command lines sampled every 50 ms from $first; the run's cgroup: $(cat "$ACC_DIR/state/harden-2.cgroup")"
}

@test "AC-2.15: the second harden exits 0" {
  cat "$ACC_DIR/state/harden-2.rc"
  [ "$(cat "$ACC_DIR/state/harden-2.rc")" -eq 0 ]
  grep -q 'Done. Logs under: /var/log/linux-setup' "$ACC_DIR/logs/harden-2.log"
}

@test "AC-2.15: the second harden leaves every file of the first run byte for byte as it was" {
  acc_diff <(sed '/^== backups$/,$d' "$ACC_DIR/state/harden-2-before.sha256") \
    <(sed '/^== backups$/,$d' "$ACC_DIR/state/harden-2-after.sha256")
}

@test "AC-2.15: the second harden adds no backup" {
  acc_diff <(sed -n '/^== backups$/,$p' "$ACC_DIR/state/harden-2-before.sha256") \
    <(sed -n '/^== backups$/,$p' "$ACC_DIR/state/harden-2-after.sha256")
}

@test "AC-2.15: the second harden restarts no running service except linux-setupd.service" {
  local unit before after restarted=() stopped=()
  while read -r unit before; do
    after="$(awk -v u="$unit" '$1 == u { print $2 }' "$ACC_DIR/state/services-2-after")"
    if [ "$unit" = linux-setupd.service ]; then continue; fi
    if [ -z "$after" ]; then
      # Not running any more: a stop is no restart (a service that exits
      # when idle does so on its own); listed for the record.
      stopped+=("$unit")
    elif [ "$after" != "$before" ]; then
      restarted+=("$unit (ActiveEnterTimestampMonotonic $before, then $after)")
    fi
  done < "$ACC_DIR/state/services-2-before"
  printf 'not running after the second harden: %s\n' "${stopped[*]:-none}"
  printf 'restarted: %s\n' "${restarted[@]:-none}" >&2
  [ "${#restarted[@]}" -eq 0 ]
}

@test "AC-2.16: the process table of the second run is complete enough to show the steps it runs" {
  # Positive control: harden runs apt install on every run (Hardening
  # Guide, "Still on every harden"); the sampler must have seen it.
  expect_count -ge 1 apt install
}

@test "AC-2.16: apt update is skipped, and the log says so and why" {
  grep -E 'apt update skipped: the package lists are .+ old, the limit is .+ \(age of .+\)' "$ACC_DIR/logs/harden-2.log"
  acc_absent 'apt update runs:' "$ACC_DIR/logs/harden-2.log"
  expect_count -eq 0 apt update
}

@test "AC-2.16: rkhunter --propupd is skipped, and the log says so and why" {
  grep -E 'rkhunter --propupd skipped: no package changed since the last one \(.+ is not newer than .+\)' "$ACC_DIR/logs/harden-2.log"
  acc_absent 'rkhunter --propupd runs:' "$ACC_DIR/logs/harden-2.log"
  expect_count -eq 0 rkhunter --propupd
}

@test "AC-2.16: the Falco package is not installed again" {
  acc_pkg_installed falco
  acc_absent 'Adding Falco official repository' "$ACC_DIR/logs/harden-2.log"
  expect_count -eq 0 apt-get install falco
}

@test "AC-2.16: the daemon's venv is not created again and dbus-next is not installed again" {
  expect_count -eq 0 python3 -m venv
  expect_count -eq 0 pip install
}

@test "AC-2.16: no scanner runs in the second harden" {
  grep -F 'Lynis and chkrootkit do not run in harden' "$ACC_DIR/logs/harden-2.log"
  sudo jq -e '[.findings[]?.id] | index("scan.not_run_in_harden") != null' "$(cat "$ACC_DIR/state/harden-2.json.path")"
  elsewhere lynis
  elsewhere chkrootkit
  expect_count -eq 0 lynis
  expect_count -eq 0 chkrootkit
}
