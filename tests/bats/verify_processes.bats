#!/usr/bin/env bats
# Tests for scripts/verify-processes.sh (issue #58).
# Snapshot analysis of running processes: flags suspicious executables,
# deleted binaries, unowned binaries, shells spawned by daemons,
# unexpected root processes and unexpected listeners.
# TDD: these tests are written before the implementation.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  SCRIPT="$REPO_ROOT/scripts/verify-processes.sh"
  FIXTURE="$(mktemp -d)"
  PROC="$FIXTURE/proc"
  OUT="$FIXTURE/report.json"
  mkdir -p "$PROC"
}

teardown() {
  rm -rf "$FIXTURE"
}

# make_proc <pid> <comm> <exe-target> <uid> <ppid>
make_proc() {
  local pid="$1" comm="$2" exe="$3" uid="$4" ppid="$5"
  mkdir -p "$PROC/$pid"
  printf '%s\n' "$comm" > "$PROC/$pid/comm"
  printf 'Name:\t%s\nPPid:\t%s\nUid:\t%s\t%s\t%s\t%s\n' \
    "$comm" "$ppid" "$uid" "$uid" "$uid" "$uid" > "$PROC/$pid/status"
  ln -s "$exe" "$PROC/$pid/exe"
}

run_verify() {
  run bash "$SCRIPT" --proc-root "$PROC" --json-out "$OUT" \
    --no-package-check --no-listener-check "$@"
}

findings_with_id() {
  jq -r --arg id "$1" '[.findings[] | select(.id == $id)] | length' "$OUT"
}

@test "script exists and is executable" {
  [ -x "$SCRIPT" ]
}

@test "clean process produces no findings and exit 0" {
  make_proc 1 systemd /usr/lib/systemd/systemd 0 0
  make_proc 500 bash /usr/bin/bash 1000 1
  run_verify
  [ "$status" -eq 0 ]
  [ "$(jq '.findings | length' "$OUT")" -eq 0 ]
}

@test "executable in /tmp is flagged high (proc.tmp_exec)" {
  make_proc 666 evil /tmp/evil 1000 1
  run_verify
  [ "$status" -eq 1 ]
  [ "$(findings_with_id proc.tmp_exec)" -eq 1 ]
  [ "$(jq -r '.findings[0].severity' "$OUT")" = "high" ]
}

@test "executable in /dev/shm is flagged (proc.tmp_exec)" {
  make_proc 667 evil /dev/shm/evil 0 1
  run_verify
  [ "$(findings_with_id proc.tmp_exec)" -eq 1 ]
}

@test "deleted executable is flagged high (proc.deleted_exec)" {
  make_proc 668 malware '/usr/bin/malware (deleted)' 1000 1
  run_verify
  [ "$status" -eq 1 ]
  [ "$(findings_with_id proc.deleted_exec)" -eq 1 ]
  [ "$(jq -r '.findings[] | select(.id == "proc.deleted_exec") | .severity' "$OUT")" = "high" ]
}

@test "shell spawned by network daemon is flagged (proc.shell_from_daemon)" {
  make_proc 100 nginx /usr/sbin/nginx 0 1
  make_proc 101 bash /usr/bin/bash 0 100
  run_verify
  [ "$(findings_with_id proc.shell_from_daemon)" -eq 1 ]
}

@test "shell spawned by sshd is not flagged" {
  make_proc 200 sshd /usr/sbin/sshd 0 1
  make_proc 201 bash /usr/bin/bash 1000 200
  run_verify
  [ "$(findings_with_id proc.shell_from_daemon)" -eq 0 ]
}

@test "root process outside system dirs is flagged (proc.root_unexpected)" {
  make_proc 300 miner /home/user/miner 0 1
  run_verify
  [ "$(findings_with_id proc.root_unexpected)" -eq 1 ]
}

@test "non-root process outside system dirs is not flagged as root_unexpected" {
  make_proc 301 app /home/user/app 1000 1
  run_verify
  [ "$(findings_with_id proc.root_unexpected)" -eq 0 ]
}

@test "allowlist suppresses findings by exe path" {
  make_proc 400 special /home/user/special 0 1
  printf '%s\n' "/home/user/special" > "$FIXTURE/allow"
  run_verify --allowlist "$FIXTURE/allow"
  [ "$status" -eq 0 ]
  [ "$(jq '.findings | length' "$OUT")" -eq 0 ]
}

@test "allowlist suppresses findings by comm" {
  make_proc 401 special /etc/special 0 1
  printf '%s\n' "special" > "$FIXTURE/allow"
  run_verify --allowlist "$FIXTURE/allow"
  [ "$(jq '.findings | length' "$OUT")" -eq 0 ]
}

@test "allowlist ignores comments and blank lines" {
  make_proc 402 special /etc/special 0 1
  printf '# comment\n\nspecial\n' > "$FIXTURE/allow"
  run_verify --allowlist "$FIXTURE/allow"
  [ "$(jq '.findings | length' "$OUT")" -eq 0 ]
}

@test "unowned binary is flagged when package query fails (proc.unowned_exec)" {
  make_proc 500 rogue /usr/local/bin/rogue 1000 1
  # stub dpkg that always reports "not owned"
  mkdir -p "$FIXTURE/bin"
  printf '#!/bin/sh\nexit 1\n' > "$FIXTURE/bin/dpkg"
  chmod +x "$FIXTURE/bin/dpkg"
  PATH="$FIXTURE/bin:$PATH" run bash "$SCRIPT" \
    --proc-root "$PROC" --json-out "$OUT" --no-listener-check --pm apt
  [ "$(findings_with_id proc.unowned_exec)" -eq 1 ]
}

@test "owned binary is not flagged when package query succeeds" {
  make_proc 501 tool /usr/local/bin/tool 1000 1
  mkdir -p "$FIXTURE/bin"
  printf '#!/bin/sh\nexit 0\n' > "$FIXTURE/bin/dpkg"
  chmod +x "$FIXTURE/bin/dpkg"
  PATH="$FIXTURE/bin:$PATH" run bash "$SCRIPT" \
    --proc-root "$PROC" --json-out "$OUT" --no-listener-check --pm apt
  [ "$(findings_with_id proc.unowned_exec)" -eq 0 ]
}

@test "snap-owned binary is not flagged as unowned (dpkg does not know snaps)" {
  make_proc 502 idea /snap/intellij-idea-ultimate/885/bin/idea 1000 1
  mkdir -p "$FIXTURE/bin"
  printf '#!/bin/sh\nexit 1\n' > "$FIXTURE/bin/dpkg"
  chmod +x "$FIXTURE/bin/dpkg"
  PATH="$FIXTURE/bin:$PATH" run bash "$SCRIPT" \
    --proc-root "$PROC" --json-out "$OUT" --no-listener-check --pm apt
  [ "$(findings_with_id proc.unowned_exec)" -eq 0 ]
}

@test "unexpected listener is flagged (proc.unexpected_listener)" {
  make_proc 600 backdoor /usr/bin/backdoor 1000 1
  mkdir -p "$FIXTURE/bin"
  cat > "$FIXTURE/bin/ss" <<'EOF'
#!/bin/sh
echo 'tcp LISTEN 0 128 0.0.0.0:4444 0.0.0.0:* users:(("backdoor",pid=600,fd=3))'
EOF
  chmod +x "$FIXTURE/bin/ss"
  PATH="$FIXTURE/bin:$PATH" run bash "$SCRIPT" \
    --proc-root "$PROC" --json-out "$OUT" --no-package-check
  [ "$(findings_with_id proc.unexpected_listener)" -eq 1 ]
}

@test "expected listener (sshd) is not flagged" {
  make_proc 601 sshd /usr/sbin/sshd 0 1
  mkdir -p "$FIXTURE/bin"
  cat > "$FIXTURE/bin/ss" <<'EOF'
#!/bin/sh
echo 'tcp LISTEN 0 128 0.0.0.0:22 0.0.0.0:* users:(("sshd",pid=601,fd=3))'
EOF
  chmod +x "$FIXTURE/bin/ss"
  PATH="$FIXTURE/bin:$PATH" run bash "$SCRIPT" \
    --proc-root "$PROC" --json-out "$OUT" --no-package-check
  [ "$(findings_with_id proc.unexpected_listener)" -eq 0 ]
}

@test "JSON findings carry the shared schema fields" {
  make_proc 700 evil /tmp/evil 1000 1
  run_verify
  [ "$(jq -r '.findings[0] | has("id") and has("title") and has("severity") and has("status") and has("source")' "$OUT")" = "true" ]
  [ "$(jq -r '.findings[0].status' "$OUT")" = "unfixed" ]
  [ "$(jq -r '.findings[0].source' "$OUT")" = "processes" ]
}

@test "kernel threads without exe are skipped" {
  mkdir -p "$PROC/2"
  printf 'kthreadd\n' > "$PROC/2/comm"
  printf 'Name:\tkthreadd\nPPid:\t0\nUid:\t0\t0\t0\t0\n' > "$PROC/2/status"
  run_verify
  [ "$status" -eq 0 ]
  [ "$(jq '.findings | length' "$OUT")" -eq 0 ]
}

@test "real /proc run produces valid JSON without crashing" {
  run bash "$SCRIPT" --json-out "$OUT" --no-package-check --no-listener-check
  [ "$status" -le 1 ]
  jq -e '.findings | type == "array"' "$OUT"
}

# --- Names and paths are read and reported exactly --------------------------
# A process name or an executable path can hold any byte but NUL. Each is
# read whole, nothing cut from its end, and reported escaped; a control
# character in it is a finding of its own, and the process's other
# findings are reported as well.

# field_of <id> <field>: the field of the one finding with that id.
field_of() {
  jq -r --arg id "$1" --arg f "$2" '.findings[] | select(.id == $id) | .[$f]' "$OUT"
}

@test "a tab in a process name keeps the process's findings" {
  make_proc 800 $'ev\til' /tmp/evil 1000 1
  run_verify
  [ "$status" -eq 1 ]
  [ "$(findings_with_id proc.tmp_exec)" -eq 1 ]
  [ "$(findings_with_id proc.control_characters)" -eq 1 ]
  [ "$(field_of proc.tmp_exec comm)" = 'ev\til' ]
  [ "$(field_of proc.control_characters severity)" = "high" ]
}

@test "a newline in an executable path keeps the process's findings" {
  make_proc 801 evil $'/tmp/ev\nil' 1000 1
  run_verify
  [ "$status" -eq 1 ]
  [ "$(findings_with_id proc.tmp_exec)" -eq 1 ]
  [ "$(findings_with_id proc.control_characters)" -eq 1 ]
  [ "$(field_of proc.tmp_exec exe)" = '/tmp/ev\nil' ]
}

@test "a process name is read with its own trailing newline" {
  make_proc 802 $'special\n' /usr/bin/special 1000 1
  run_verify
  [ "$status" -eq 1 ]
  [ "$(jq '.findings | length' "$OUT")" -eq 1 ]
  [ "$(field_of proc.control_characters comm)" = 'special\n' ]
}

@test "an escape character in a process name is reported escaped" {
  make_proc 803 $'\033[1mok' /usr/bin/ok 1000 1
  run_verify
  [ "$status" -eq 1 ]
  [ "$(jq '.findings | length' "$OUT")" -eq 1 ]
  [ "$(field_of proc.control_characters comm)" = '\x1b[1mok' ]
}

@test "a path that is not UTF-8 is reported escaped" {
  make_proc 804 evil $'/tmp/ev\377il' 1000 1
  run_verify
  [ "$status" -eq 1 ]
  [ "$(findings_with_id proc.tmp_exec)" -eq 1 ]
  [ "$(findings_with_id proc.control_characters)" -eq 0 ]
  [ "$(field_of proc.tmp_exec exe)" = '/tmp/ev\xffil' ]
}

@test "a control character next to a byte that is not UTF-8 is found" {
  make_proc 805 evil $'/tmp/\377\tx' 1000 1
  run_verify
  [ "$status" -eq 1 ]
  [ "$(findings_with_id proc.tmp_exec)" -eq 1 ]
  [ "$(findings_with_id proc.control_characters)" -eq 1 ]
  [ "$(field_of proc.control_characters exe)" = '/tmp/\xff\tx' ]
}

# --- Allowlisted names and expected listeners -------------------------------
# An allowlist entry that is a name, and an expected listener, stand for the
# program of that file name installed in a directory only root can write:
# the process name is the executable's file name as the kernel keeps it
# (its first 15 bytes), and the executable's directory and every directory
# above it are writable by root only. An entry that starts with "/" is a
# path and matches the executable exactly.

# make_ss <line>: an ss on PATH that prints one listening socket.
make_ss() {
  mkdir -p "$FIXTURE/bin"
  printf '%s\n' "$1" > "$FIXTURE/ss.out"
  printf '#!/bin/sh\ncat "%s"\n' "$FIXTURE/ss.out" > "$FIXTURE/bin/ss"
  chmod +x "$FIXTURE/bin/ss"
}

run_verify_listeners() {
  PATH="$FIXTURE/bin:$PATH" run bash "$SCRIPT" --proc-root "$PROC" \
    --json-out "$OUT" --no-package-check "$@"
}

@test "an allowlisted name holds only for an executable in a directory only root can write" {
  mkdir -p "$FIXTURE/home"
  make_proc 810 special "$FIXTURE/home/special" 0 1
  printf '%s\n' "special" > "$FIXTURE/allow"
  run_verify --allowlist "$FIXTURE/allow"
  [ "$status" -eq 1 ]
  [ "$(findings_with_id proc.root_unexpected)" -eq 1 ]
}

@test "an allowlisted name holds only for the executable of that file name" {
  make_proc 815 special /etc/other 0 1
  printf '%s\n' "special" > "$FIXTURE/allow"
  run_verify --allowlist "$FIXTURE/allow"
  [ "$status" -eq 1 ]
  [ "$(findings_with_id proc.root_unexpected)" -eq 1 ]
}

@test "an allowlisted name is compared with the file name byte by byte" {
  # Ten two-byte characters: 20 bytes. The kernel keeps the first 15 bytes
  # as the process name, so the whole file name is never the name of a
  # process that runs this file, although it has fewer than 15 characters.
  local a=$'\303\244' long
  long="$a$a$a$a$a$a$a$a$a$a"
  make_proc 816 "$long" "/etc/$long" 0 1
  printf '%s\n' "$long" > "$FIXTURE/allow"
  run_verify --allowlist "$FIXTURE/allow"
  [ "$status" -eq 1 ]
  [ "$(findings_with_id proc.root_unexpected)" -eq 1 ]
}

@test "an allowlisted name holds for a file name cut to its first 15 bytes" {
  local a=$'\303\244' long cut
  long="$a$a$a$a$a$a$a$a$a$a"
  cut="$a$a$a$a$a$a$a"$'\303'
  make_proc 817 "$cut" "/etc/$long" 0 1
  printf '%s\n' "$cut" > "$FIXTURE/allow"
  run_verify --allowlist "$FIXTURE/allow"
  [ "$status" -eq 0 ]
  [ "$(jq '.findings | length' "$OUT")" -eq 0 ]
}

@test "an allowlisted name holds for a deleted executable of that file name" {
  make_proc 818 special '/etc/special (deleted)' 0 1
  printf '%s\n' "special" > "$FIXTURE/allow"
  run_verify --allowlist "$FIXTURE/allow"
  [ "$status" -eq 0 ]
  [ "$(jq '.findings | length' "$OUT")" -eq 0 ]
}

@test "an expected listener holds only for an executable in a directory only root can write" {
  mkdir -p "$FIXTURE/home"
  make_proc 811 sshd "$FIXTURE/home/sshd" 1000 1
  make_ss 'tcp LISTEN 0 128 0.0.0.0:2222 0.0.0.0:* users:(("sshd",pid=811,fd=3))'
  run_verify_listeners
  [ "$(findings_with_id proc.unexpected_listener)" -eq 1 ]
}

@test "an expected listener holds only for the executable of that file name" {
  make_proc 819 sshd /usr/bin/env 0 1
  make_ss 'tcp LISTEN 0 128 0.0.0.0:2222 0.0.0.0:* users:(("sshd",pid=819,fd=3))'
  run_verify_listeners
  [ "$(findings_with_id proc.unexpected_listener)" -eq 1 ]
}

@test "an expected listener holds for a file name cut to its first 15 bytes" {
  # systemd-resolved runs as systemd-resolve: 16 bytes cut to 15.
  make_proc 820 systemd-resolve /usr/lib/systemd/systemd-resolved 991 1
  make_ss 'udp UNCONN 0 0 127.0.0.53%lo:53 0.0.0.0:* users:(("systemd-resolve",pid=820,fd=14))'
  run_verify_listeners
  [ "$(findings_with_id proc.unexpected_listener)" -eq 0 ]
}

@test "an expected listener holds for a deleted executable of that file name" {
  make_proc 821 sshd '/usr/sbin/sshd (deleted)' 0 1
  make_ss 'tcp LISTEN 0 128 0.0.0.0:22 0.0.0.0:* users:(("sshd",pid=821,fd=3))'
  run_verify_listeners
  [ "$(findings_with_id proc.unexpected_listener)" -eq 0 ]
}

@test "an allowlisted name holds for a listener only for an executable in a directory only root can write" {
  mkdir -p "$FIXTURE/home"
  make_proc 812 myd "$FIXTURE/home/myd" 1000 1
  make_ss 'tcp LISTEN 0 128 0.0.0.0:7000 0.0.0.0:* users:(("myd",pid=812,fd=3))'
  printf '%s\n' "myd" > "$FIXTURE/allow"
  run_verify_listeners --allowlist "$FIXTURE/allow"
  [ "$(findings_with_id proc.unexpected_listener)" -eq 1 ]
}

@test "an allowlisted name holds for a listener only for the executable of that file name" {
  make_proc 822 myd /usr/bin/env 1000 1
  make_ss 'tcp LISTEN 0 128 0.0.0.0:7000 0.0.0.0:* users:(("myd",pid=822,fd=3))'
  printf '%s\n' "myd" > "$FIXTURE/allow"
  run_verify_listeners --allowlist "$FIXTURE/allow"
  [ "$(findings_with_id proc.unexpected_listener)" -eq 1 ]
}

@test "an allowlisted name holds for a listener running the file of that name in a directory only root can write" {
  make_proc 813 myd /usr/bin/myd 1000 1
  make_ss 'tcp LISTEN 0 128 0.0.0.0:7000 0.0.0.0:* users:(("myd",pid=813,fd=3))'
  printf '%s\n' "myd" > "$FIXTURE/allow"
  run_verify_listeners --allowlist "$FIXTURE/allow"
  [ "$(findings_with_id proc.unexpected_listener)" -eq 0 ]
}

@test "an allowlisted path matches a listener's executable" {
  make_proc 814 myd /usr/bin/myd 1000 1
  make_ss 'tcp LISTEN 0 128 0.0.0.0:7000 0.0.0.0:* users:(("myd",pid=814,fd=3))'
  printf '%s\n' "/usr/bin/myd" > "$FIXTURE/allow"
  run_verify_listeners --allowlist "$FIXTURE/allow"
  [ "$(findings_with_id proc.unexpected_listener)" -eq 0 ]
}
