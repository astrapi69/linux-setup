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
  make_proc 401 special /home/user/special 0 1
  printf '%s\n' "special" > "$FIXTURE/allow"
  run_verify --allowlist "$FIXTURE/allow"
  [ "$(jq '.findings | length' "$OUT")" -eq 0 ]
}

@test "allowlist ignores comments and blank lines" {
  make_proc 402 special /home/user/special 0 1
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
