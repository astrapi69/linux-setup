#!/usr/bin/env bash
# Prints the bats files one part of a split CI run executes, one path per line.
#
#   split-bats-files.sh PART PARTS < list
#
# The bats suite takes about a quarter of an hour on one runner, nearly all
# of it in the tests that run the provisioning scripts as root. Those tests
# change the system they run on, so they cannot run side by side on one
# machine. The CI workflow runs the suite in PARTS jobs instead, each on a
# runner of its own, and every job runs the files this prints for its PART.
#
# list is what select-bats-files.sh printed: the path of a bats file, or of a
# directory, which stands for the *.bats files directly in it, one per line.
# Every file of the list is in exactly one part, whatever the order of the
# list. The files are dealt largest first (size in bytes, then path), each to
# the part that holds the fewest bytes so far, the lowest-numbered of
# several. So no two parts differ by more than the largest file, and one
# checkout gives the same parts on every runner. The size of a file stands
# for the time its tests take: a rough measure, and nothing depends on it but
# how even the parts are.
#
# A path that is neither a file nor a directory stops the split with exit 1
# and no output: a file that is left out would be tests that silently do not
# run. An empty list gives every part nothing.
#
# Run it from the directory the paths are relative to. The files go to
# stdout, their count to stderr. A path with a tab or a newline in it is not
# supported.
set -euo pipefail
export LC_ALL=C

note() { printf 'split-bats-files: %s\n' "$*" >&2; }

usage() {
  printf 'usage: %s PART PARTS < list\n' "${0##*/}" >&2
  exit 2
}

# A count as it is written without a sign or a leading zero, of at most
# three digits: nothing else reaches the arithmetic below.
is_count() {
  case "$1" in
    '' | 0* | *[!0-9]* | ????*) return 1 ;;
  esac
}

if [ "$#" -ne 2 ] || ! is_count "$1" || ! is_count "$2" || [ "$1" -gt "$2" ]; then
  usage
fi
part="$1"
parts="$2"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
tab="$(printf '\t')"

# The files of the list, each once.
: > "$work/files"
while IFS= read -r path || [ -n "$path" ]; do
  [ -n "$path" ] || continue
  if [ -d "$path" ]; then
    # tests/bats/ and tests/bats are one directory.
    while [ "$path" != "/" ] && [ "${path%/}" != "$path" ]; do
      path="${path%/}"
    done
    for file in "$path"/*.bats; do
      if [ -f "$file" ]; then
        printf '%s\n' "$file" >> "$work/files"
      fi
    done
  elif [ -f "$path" ]; then
    printf '%s\n' "$path" >> "$work/files"
  else
    note "$path is neither a file nor a directory"
    exit 1
  fi
done
sort -u -o "$work/files" "$work/files"

# Largest first, files of one size in path order.
: > "$work/sized"
while IFS= read -r file; do
  printf '%s\t%s\n' "$(($(wc -c < "$file")))" "$file" >> "$work/sized"
done < "$work/files"
sort -t "$tab" -k1,1nr -k2 -o "$work/sized" "$work/sized"

load=()
for ((i = 0; i < parts; i++)); do
  load[i]=0
done
total=0
: > "$work/mine"
while IFS="$tab" read -r size file; do
  least=0
  for ((i = 1; i < parts; i++)); do
    if [ "${load[i]}" -lt "${load[least]}" ]; then
      least="$i"
    fi
  done
  load[least]=$((load[least] + size))
  total=$((total + 1))
  if [ "$least" -eq "$((part - 1))" ]; then
    printf '%s\n' "$file" >> "$work/mine"
  fi
done < "$work/sized"
sort -o "$work/mine" "$work/mine"

note "part $part of $parts: $(($(wc -l < "$work/mine"))) of $total bats files"
cat "$work/mine"
