#!/usr/bin/env bats
# A profile is a name, never a path. provision-security.sh takes a profile
# only as the name of a file in security/profiles: 1 to 64 ASCII letters,
# digits, "_" and "-", the first a letter or digit. It reads no other file
# as a profile. Plan mode needs no root.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  FIXTURE="$(mktemp -d)"
  PLAN="$FIXTURE/plan.json"
}

teardown() {
  rm -rf "$FIXTURE"
}

run_plan() {
  run env LS_PLAN_OUT="$PLAN" bash "$REPO_ROOT/scripts/provision-security.sh" plan --profile "$1"
}

# The profile value that leads from security/profiles up to the root
# directory and down to $1 (the script appends ".conf").
from_profiles_to() {
  local up="" dir
  dir="$(cd "$REPO_ROOT/security/profiles" && pwd -P)"
  while [[ "$dir" != "/" ]]; do
    up+="../"
    dir="$(dirname -- "$dir")"
  done
  printf '%s%s' "$up" "${1#/}"
}

@test "plan reads no profile from outside security/profiles" {
  local marker="$FIXTURE/sourced"
  # Read as a profile, this file leaves the marker beside it.
  printf ': > %q\n' "$marker" > "$FIXTURE/elsewhere.conf"
  run_plan "$(from_profiles_to "$FIXTURE/elsewhere")"
  echo "$output"
  [ "$status" -ne 0 ]
  [ ! -e "$marker" ]
  [[ "$output" == *"Not a profile name"* ]]
}

@test "plan refuses every profile value that is not a name" {
  local value long
  long="$(printf 'a%.0s' {1..65})"
  for value in ../profiles/server ./desktop .. /desktop "" -desktop $'desktop\nserver' "$long" desktop.conf; do
    rm -f "$PLAN"
    run_plan "$value"
    [ "$status" -ne 0 ]
    [[ "$output" == *"Not a profile name"* ]]
    [[ "$output" != *"== Profile: "* ]]
    [ ! -e "$PLAN" ]
  done
}

@test "is_profile_name takes a name and nothing else" {
  local value long64 long65
  long64="$(printf 'a%.0s' {1..64})"
  long65="${long64}a"
  source "$REPO_ROOT/scripts/common.sh"
  for value in desktop server minimal a "$long64" Z9_-x; do
    is_profile_name "$value"
  done
  for value in ../profiles/server ./desktop .. /desktop "" -desktop _desktop $'desktop\nserver' $'desktop\n' \
    "$long65" desktop.conf 'desk top' 'desk*' $'d\xd0\xb5sktop'; do
    run is_profile_name "$value"
    [ "$status" -ne 0 ]
  done
}

@test "plan takes every profile of security/profiles by its name" {
  local conf name count=0
  for conf in "$REPO_ROOT"/security/profiles/*.conf; do
    name="$(basename -- "$conf" .conf)"
    rm -f "$PLAN"
    run_plan "$name"
    [ "$status" -eq 0 ]
    run jq -r '.profile' "$PLAN"
    [ "$output" = "$name" ]
    count=$((count + 1))
  done
  [ "$count" -ge 3 ]
}

@test "plan still names an unknown profile that is a name" {
  run_plan nope
  [ "$status" -ne 0 ]
  [[ "$output" == *"Unknown profile: nope"* ]]
}
