#!/usr/bin/env bats
# The shell side of mail.recipient (scripts/common.sh): is_mail_address
# takes one e-mail address in the form the settings store takes
# (backend/validation/settings.py), and
# set_mail_recipient writes CHKROOTKIT_MAIL_TO into a file root shells
# source (etc/cron.daily/chkrootkit.sh) only as an empty value or such an
# address, so that sh reads the line back as the same text. Any other value
# is refused before the file is touched. The file is one in the test's
# temporary directory; no root.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  FIXTURE="$(mktemp -d)"
  ENV_FILE="$FIXTURE/security.env"
  # shellcheck source=../../scripts/common.sh
  source "$REPO_ROOT/scripts/common.sh"
  LONGEST="$(printf 'a%.0s' {1..64})@$(printf 'b%.0s' {1..63}).$(printf 'c%.0s' {1..63}).$(printf 'd%.0s' {1..61})"
}

teardown() {
  rm -rf "$FIXTURE"
}

# The content set_mail_recipient starts from in every case.
plant() {
  printf 'EMAIL="x@y.z"\nCHKROOTKIT_MAIL_TO="old@example.org"\nFALCO_MIN_LEVEL="WARNING"\n' > "$ENV_FILE"
}

@test "the length cases are at the limits" {
  [ "${#LONGEST}" -eq 254 ]
}

@test "set_mail_recipient writes an address or an empty value as data sh reads back" {
  local address
  for address in a@b.c root@localhost first.last+tag@sub.example.org \
    x_y-z@mail-host.example.org A1@EXAMPLE.ORG "$LONGEST" ""; do
    echo "case: '$address'"
    plant
    if [ -n "$address" ]; then
      run is_mail_address "$address"
      [ "$status" -eq 0 ]
    fi
    run set_mail_recipient "$ENV_FILE" "$address"
    [ "$status" -eq 0 ]
    [ "$(cat "$ENV_FILE")" = "$(printf 'EMAIL="x@y.z"\nCHKROOTKIT_MAIL_TO="%s"\nFALCO_MIN_LEVEL="WARNING"' "$address")" ]
    run sh -c '. "$1" && printf "%s" "$CHKROOTKIT_MAIL_TO"' _ "$ENV_FILE"
    [ "$status" -eq 0 ]
    [ "$output" = "$address" ]
  done
}

@test "set_mail_recipient appends the line to a file without one and creates a missing file" {
  printf 'EMAIL="x@y.z"\n' > "$ENV_FILE"
  run set_mail_recipient "$ENV_FILE" a@b.c
  [ "$status" -eq 0 ]
  [ "$(cat "$ENV_FILE")" = "$(printf 'EMAIL="x@y.z"\nCHKROOTKIT_MAIL_TO="a@b.c"')" ]
  rm -f "$ENV_FILE"
  run set_mail_recipient "$ENV_FILE" a@b.c
  [ "$status" -eq 0 ]
  [ "$(cat "$ENV_FILE")" = 'CHKROOTKIT_MAIL_TO="a@b.c"' ]
}

@test "set_mail_recipient keeps the mode of the file" {
  plant
  chmod 0640 "$ENV_FILE"
  run set_mail_recipient "$ENV_FILE" a@b.c
  [ "$status" -eq 0 ]
  [ "$(stat -c '%a' "$ENV_FILE")" = "640" ]
}

@test "set_mail_recipient writes nothing for a value that is not an address" {
  local names=(
    "a double quote" "a single quote" "a newline" "a command substitution"
    "a backtick" "a semicolon" "a backslash" "a space" "a tab" "two @" "no @"
    "a leading dash" "a leading dot" "two dots in a row" "an empty local part"
    "an empty domain" "a domain label that starts with a dash" "a trailing dot"
    "non-ASCII" "a local part of 65 characters" "255 characters"
  )
  local values=(
    'a"b@example.org' "a'b@example.org" $'a@example.org\nX=1' '$(true)@example.org'
    '`true`@example.org' 'a;b@example.org' 'a\b@example.org' 'a b@example.org' $'a\tb@example.org' 'a@b@example.org' 'example.org'
    '-a@example.org' '.a@example.org' 'a..b@example.org' '@example.org'
    'a@' 'a@-example.org' 'a@example.org.'
    $'\xc3\xa4@example.org' "$(printf 'a%.0s' {1..65})@example.org" "${LONGEST}d"
  )
  [ "${#names[@]}" -eq "${#values[@]}" ]
  [ "${#values[20]}" -eq 255 ]
  local i
  for i in "${!names[@]}"; do
    echo "case: ${names[$i]}"
    plant
    cp "$ENV_FILE" "$FIXTURE/before"
    run is_mail_address "${values[$i]}"
    [ "$status" -eq 1 ]
    run set_mail_recipient "$ENV_FILE" "${values[$i]}"
    [ "$status" -eq 1 ]
    cmp "$FIXTURE/before" "$ENV_FILE"
  done
}
