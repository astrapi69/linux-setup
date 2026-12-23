#!/usr/bin/env bats
# json_set writes the top-level metadata keys of the run JSON of
# provision-security.sh (run_id, distro, profile, mode, finished). These tests
# pin the shape an audit run writes and how json_set treats its key.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  SCRIPT="$REPO_ROOT/scripts/provision-security.sh"
  WORK="$(mktemp -d)"
}

teardown() {
  rm -rf "$WORK"
}

# The definition of json_set as provision-security.sh has it, read from the
# script itself: the script runs on load and cannot be sourced.
json_set_definition() {
  sed -n '/^json_set() {$/,/^}$/p' "$SCRIPT"
}

# call_json_set <key> <value>: runs that json_set on $WORK/run.json, which
# starts as {"x":"1"}.
call_json_set() {
  local definition
  definition="$(json_set_definition)"
  [ -n "$definition" ] || { echo "json_set not found in $SCRIPT"; return 1; }
  printf '%s\n' '{"x":"1"}' > "$WORK/run.json"
  run bash -c 'eval "$1" && JSON_FILE="$2" && json_set "$3" "$4"' _ \
    "$definition" "$WORK/run.json" "$1" "$2"
}

@test "an audit run writes its metadata keys as top-level strings, finished last" {
  [ -n "${GITHUB_ACTIONS:-}" ] || skip "runs as root, only on the CI runner"
  local stub
  stub="$WORK/stub"
  mkdir -p "$stub"
  local cmd
  for cmd in apt apt-get ufw systemctl rkhunter chkrootkit lynis sysctl curl gpg sshd; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$stub/$cmd"
    chmod +x "$stub/$cmd"
  done
  printf '#!/usr/bin/env bash\nexec cat\n' > "$stub/tee"
  chmod +x "$stub/tee"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "$stub/sudo"
  chmod +x "$stub/sudo"

  run sudo env PATH="$stub:$PATH" bash "$SCRIPT" audit
  [ "$status" -le 1 ]
  local run_json
  run_json="$(printf '%s\n' "$output" | grep -oE '/var/log/linux-setup/provision-security_[0-9_-]+\.json' | tail -n 1)"
  [ -n "$run_json" ]

  local keys
  keys="$(sudo jq -c 'keys_unsorted' "$run_json")"
  echo "keys of $run_json: $keys"
  [ "$keys" = '["run_id","distro","profile","mode","findings","finished"]' ]
  [ "$(sudo jq -r '[.run_id, .distro, .profile, .mode, .finished] | map(type) | unique | join(",")' "$run_json")" = "string" ]
  [ "$(sudo jq -r '.profile' "$run_json")" = "desktop" ]
  [ "$(sudo jq -r '.mode' "$run_json")" = "audit" ]
  [ "$(sudo jq -r '.findings | type' "$run_json")" = "array" ]
}

@test "json_set sets a plain key as a top-level string and keeps the other keys" {
  local key
  for key in run_id distro profile mode finished; do
    call_json_set "$key" "42"
    [ "$status" -eq 0 ] || { echo "key $key: status $status: $output"; return 1; }
    [ "$(jq -c . "$WORK/run.json")" = "{\"x\":\"1\",\"$key\":\"42\"}" ] \
      || { echo "key $key: $(jq -c . "$WORK/run.json")"; return 1; }
  done
}

@test "json_set with a key that is not a plain identifier" {
  local key expected
  # PIN: today each segment of a dotted key becomes a top-level key holding
  # the value, and any other key is written as it is.
  for key in "a.b.c" "run-id" "run id"; do
    call_json_set "$key" "v"
    [ "$status" -eq 0 ] || { echo "key '$key': status $status: $output"; return 1; } # PIN
    case "$key" in
      a.b.c) expected='{"x":"1","a":"v","b":"v","c":"v"}' ;;               # PIN
      *) expected="{\"x\":\"1\",\"$key\":\"v\"}" ;;                       # PIN
    esac
    [ "$(jq -c . "$WORK/run.json")" = "$expected" ] \
      || { echo "key '$key': $(jq -c . "$WORK/run.json")"; return 1; } # PIN
  done
}
