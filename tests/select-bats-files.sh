#!/usr/bin/env bash
# Prints the bats files a CI run has to execute, one path per line.
#
#   select-bats-files.sh              every bats file: prints tests/bats
#   select-bats-files.sh BASE HEAD    the bats files for the change BASE..HEAD
#
# The tests that run the provisioning scripts as root take nearly all of the
# suite's quarter of an hour, and a change that touches only Markdown files
# (*.md) cannot alter what those scripts do. For such a change this prints
# only the bats files that read documentation: those that name the directory
# docs/, the path of a tracked Markdown file or the path of a changed one (a
# removed file's readers have to run as well). Every other change prints
# tests/bats, and so do a change git cannot list and an empty one: when in
# doubt, everything runs.
#
# A rename is listed as a removal and an addition (--no-renames), so a script
# renamed to *.md still counts as a changed script. Paths are read
# NUL-separated (-z): otherwise git prints a name with a non-ASCII character
# in quotes, and the quoted form does not end in .md.
#
# Run it from inside the repository. The list goes to stdout, the reason for
# it to stderr.
set -euo pipefail

ALL="tests/bats"

note() { printf 'select-bats-files: %s\n' "$*" >&2; }

everything() {
  note "$1: every bats file"
  printf '%s\n' "$ALL"
  exit 0
}

if [ "$#" -eq 0 ]; then
  everything "no change given"
fi
if [ "$#" -ne 2 ]; then
  printf 'usage: %s [BASE HEAD]\n' "${0##*/}" >&2
  exit 2
fi

cd "$(git rev-parse --show-toplevel)"

# Both ends are resolved to commit ids first, so nothing a caller passes
# reaches git diff as an option.
if ! base="$(git rev-parse --verify --quiet "$1^{commit}")" ||
  ! head="$(git rev-parse --verify --quiet "$2^{commit}")"; then
  everything "cannot list the change $1..$2"
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

if ! git diff --no-renames --name-only -z "$base" "$head" -- > "$work/changed"; then
  everything "cannot list the change $1..$2"
fi

changed=()
while IFS= read -r -d '' path; do
  changed+=("$path")
done < "$work/changed"

if [ "${#changed[@]}" -eq 0 ]; then
  everything "no file differs between $1 and $2"
fi

other=0
for path in "${changed[@]}"; do
  case "$path" in
    *.md) ;;
    *) other=$((other + 1)) ;;
  esac
done
if [ "$other" -gt 0 ]; then
  everything "${#changed[@]} changed, $other not Markdown"
fi

{
  printf '%s\n' 'docs/'
  git -c core.quotePath=false ls-files -- '*.md'
  printf '%s\n' "${changed[@]}"
} > "$work/patterns"

count=0
while IFS= read -r file; do
  [ -f "$file" ] || continue
  if grep -qF -f "$work/patterns" -- "$file"; then
    printf '%s\n' "$file"
    count=$((count + 1))
  fi
done < <(git -c core.quotePath=false ls-files -- 'tests/bats/*.bats')

note "${#changed[@]} changed, all Markdown: $count bats files read documentation"
