#!/usr/bin/env bash
set -euo pipefail

# verify-processes.sh — Snapshot analysis of running processes (issue #58).
# Complements Falco (event-driven behavior) and chkrootkit/rkhunter (signatures)
# by inspecting the currently running process list for suspicious indicators:
#   - executables running from world-writable dirs (/tmp, /var/tmp, /dev/shm)
#   - deleted executables ("/proc/<pid>/exe -> ... (deleted)")
#   - binaries not owned by any installed package (dpkg/pacman)
#   - shells spawned by network daemons
#   - root processes running outside system directories
#   - unexpected listening sockets (ss)
#   - control characters in a process name or executable path
#
# Names and paths are read whole and reported escaped (see the JSON writer).
# An allowlist entry that starts with "/" is a path and matches the
# executable exactly. Any other entry is a name; a name, like an expected
# listener, stands for the program of that file name installed in a
# directory only root can write (trusted_name). For anything else, a script
# run by an interpreter or a program that runs under another name than its
# file, give the executable's path.
#
# Usage:
#   bash scripts/verify-processes.sh [--json-out PATH] [--proc-root DIR]
#        [--allowlist FILE] [--no-package-check] [--no-listener-check]
#        [--pm apt|pacman]
#
# Exit codes: 0 = no findings, 1 = findings, 2 = usage/environment error.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./common.sh
source "${SCRIPT_DIR}/common.sh"

# ---------- Args ----------
PROC_ROOT="/proc"
JSON_OUT="${HOME}/tmp/linux_setup_processes_report.json"
ALLOWLIST=""
PACKAGE_CHECK=1
LISTENER_CHECK=1
PM_OVERRIDE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --proc-root)
      PROC_ROOT="$2"
      shift 2
      ;;
    --json-out)
      JSON_OUT="$2"
      shift 2
      ;;
    --allowlist)
      ALLOWLIST="$2"
      shift 2
      ;;
    --no-package-check)
      PACKAGE_CHECK=0
      shift
      ;;
    --no-listener-check)
      LISTENER_CHECK=0
      shift
      ;;
    --pm)
      PM_OVERRIDE="$2"
      shift 2
      ;;
    *)
      err "Unknown argument: $1"
      exit 2
      ;;
  esac
done

if [[ ! -d "$PROC_ROOT" ]]; then
  err "proc root not found: $PROC_ROOT"
  exit 2
fi
if ! command -v python3 >/dev/null 2>&1; then
  err "python3 not found; cannot write JSON."
  exit 2
fi
mkdir -p -- "$(dirname -- "$JSON_OUT")"

PM="$PM_OVERRIDE"
if [[ -z "$PM" ]]; then PM="$(pm_detect)"; fi

# ---------- Reading /proc ----------
# read_proc_text <var> <file>, read_proc_link <var> <link>: set <var> to the
# file's content or the link's target without the one newline that cat and
# readlink end it with. $(...) alone drops every trailing newline, a name's
# own included. Each fails when the file or link cannot be read.
read_proc_text() {
  local _text
  _text="$(cat -- "$2" 2>/dev/null && printf x)" || return 1
  _text="${_text%x}"
  printf -v "$1" '%s' "${_text%$'\n'}"
}

read_proc_link() {
  local _text
  _text="$(readlink -- "$2" 2>/dev/null && printf x)" || return 1
  _text="${_text%x}"
  printf -v "$1" '%s' "${_text%$'\n'}"
}

# has_control_characters <text>: true when the text holds a character of the
# class [:cntrl:] (bash(1), Pattern Matching): C0 and DEL in every locale.
has_control_characters() {
  [[ "$1" == *[[:cntrl:]]* ]]
}

# trusted_exe <exe>: true when the executable's directory and every
# directory above it are real directories (no symlink) owned by root and
# writable by neither group nor others, so only root can put a file there.
# The path must be absolute and canonical (no "//", "." or ".."), as the
# kernel gives it in /proc/<pid>/exe; a " (deleted)" suffix is ignored. The
# file itself need not exist.
trusted_exe() {
  local path="${1% (deleted)}" dir info mode
  [[ "$path" == /* && "$path" != *//* ]] || return 1
  [[ "$path/" != */./* && "$path/" != */../* ]] || return 1
  dir="${path%/*}"
  while :; do
    [[ -n "$dir" ]] || dir=/
    [[ -d "$dir" && ! -L "$dir" ]] || return 1
    info="$(stat -c '%u %a' -- "$dir" 2>/dev/null)" || return 1
    mode="${info#* }"
    [[ "${info%% *}" == 0 && "$mode" =~ ^[01234567]+$ ]] || return 1
    (((8#$mode & 8#022) == 0)) || return 1
    [[ "$dir" != / ]] || return 0
    dir="${dir%/*}"
  done
}

# names_exe <comm> <exe>: true when <comm> is the name the kernel keeps for
# a process that runs <exe>: the file name (the part after the last "/",
# without a " (deleted)" suffix) cut to its first 15 bytes, since comm
# holds at most 16 bytes with its terminating NUL (proc_pid_comm(5)). Runs
# in a subshell with LC_ALL=C, so cutting and comparing count bytes, not
# characters.
names_exe() (
  LC_ALL=C
  file="${2% (deleted)}"
  file="${file##*/}"
  [[ -n "$file" && "$1" == "${file:0:15}" ]]
)

# trusted_name <comm> <exe>: true when the name stands for the program of
# that file name installed in a directory only root can write.
trusted_name() {
  names_exe "$1" "$2" && trusted_exe "$2"
}

# ---------- Allowlist ----------
# One entry per line: an executable path (starts with "/") or a process
# name. '#' comments allowed.
allow_entries=()
if [[ -n "$ALLOWLIST" ]]; then
  if [[ ! -f "$ALLOWLIST" ]]; then
    err "allowlist not found: $ALLOWLIST"
    exit 2
  fi
  while IFS= read -r line; do
    line="${line%%#*}"
    line="$(printf '%s' "$line" | tr -d '[:space:]')"
    [[ -n "$line" ]] && allow_entries+=("$line")
  done <"$ALLOWLIST"
fi

# is_allowlisted <exe> <comm>: a path entry matches the executable exactly,
# with or without its " (deleted)" suffix; a name entry matches the process
# name only when the name stands for the program of that file name in a
# directory only root can write (trusted_name).
is_allowlisted() {
  local exe="$1" comm="$2" entry
  for entry in "${allow_entries[@]}"; do
    if [[ "$entry" == /* ]]; then
      if [[ "$entry" == "$exe" || "$entry" == "${exe% (deleted)}" ]]; then
        return 0
      fi
    elif [[ "$entry" == "$comm" ]] && trusted_name "$comm" "$exe"; then
      return 0
    fi
  done
  return 1
}

# ---------- Known-good sets ----------
SHELLS="bash sh dash zsh ash csh ksh fish"
DAEMONS="nginx apache2 httpd mysqld mariadbd postgres redis-server memcached php-fpm"
SYSTEM_PREFIXES=(/usr/ /bin/ /sbin/ /lib/ /lib64/ /opt/ /snap/ /nix/store/)
EXPECTED_LISTENERS="sshd systemd-resolve systemd-resolved cupsd avahi-daemon dnsmasq named nginx apache2 httpd master postgres mysqld mariadbd redis-server docker-proxy rootlesskit"

# Merge system settings (issue #109): allowlist entries and expected
# listeners from /etc/linux-setup/settings.json (LS_SETTINGS_FILE seam).
SETTINGS_FILE="${LS_SETTINGS_FILE:-/etc/linux-setup/settings.json}"
if [[ -f "$SETTINGS_FILE" ]] && command -v jq >/dev/null 2>&1; then
  while IFS= read -r entry; do
    [[ -n "$entry" ]] && allow_entries+=("$entry")
  done < <(jq -r '.["process.allowlist"][]?' "$SETTINGS_FILE" 2>/dev/null || true)
  while IFS= read -r entry; do
    [[ -n "$entry" ]] && EXPECTED_LISTENERS="$EXPECTED_LISTENERS $entry"
  done < <(jq -r '.["listeners.expected"][]?' "$SETTINGS_FILE" 2>/dev/null || true)
fi

in_list() {
  local needle="$1" list="$2" item
  for item in $list; do
    [[ "$item" == "$needle" ]] && return 0
  done
  return 1
}

# ---------- Findings accumulator (id, severity, pid, comm, exe, detail) ----------
# Each field ends with a NUL, the one byte a name or path cannot hold, so
# a tab or newline in a name stays inside its field.
TMPDIR="$(mktemp -d)"
cleanup() { rm -rf -- "$TMPDIR"; }
trap cleanup EXIT
FINDINGS="$TMPDIR/findings.bin"
: >"$FINDINGS"
finding_count=0

add_finding() {
  printf '%s\0%s\0%s\0%s\0%s\0%s\0' "$1" "$2" "$3" "$4" "$5" "$6" >>"$FINDINGS"
  finding_count=$((finding_count + 1))
}

# ---------- Snapshot /proc ----------
echo "== linux-setup process verification =="
checked=0
for pid_dir in "$PROC_ROOT"/[0-9]*; do
  [[ -d "$pid_dir" ]] || continue
  pid="${pid_dir##*/}"
  read_proc_link exe "$pid_dir/exe" || exe=""
  # kernel threads have no exe
  [[ -n "$exe" ]] || continue
  read_proc_text comm "$pid_dir/comm" || comm='?'
  ppid="$(awk '/^PPid:/ {print $2}' "$pid_dir/status" 2>/dev/null || echo 0)"
  uid="$(awk '/^Uid:/ {print $2}' "$pid_dir/status" 2>/dev/null || echo 0)"
  checked=$((checked + 1))

  # strip the kernel's " (deleted)" suffix for path-based checks
  path="${exe% (deleted)}"

  # Before the allowlist: no entry covers a name or path like this.
  if has_control_characters "$comm$exe"; then
    add_finding proc.control_characters high "$pid" "$comm" "$exe" \
      "Process name or executable path holds control characters"
  fi

  if is_allowlisted "$exe" "$comm"; then
    continue
  fi

  case "$path" in
    /tmp/* | /var/tmp/* | /dev/shm/*)
      add_finding proc.tmp_exec high "$pid" "$comm" "$exe" \
        "Executable runs from world-writable directory"
      ;;
  esac

  if [[ "$exe" == *" (deleted)" ]]; then
    add_finding proc.deleted_exec high "$pid" "$comm" "$exe" \
      "Executable was deleted while the process is running"
  fi

  if in_list "$comm" "$SHELLS" && [[ -r "$PROC_ROOT/$ppid/comm" ]]; then
    read_proc_text pcomm "$PROC_ROOT/$ppid/comm" || pcomm='?'
    if in_list "$pcomm" "$DAEMONS"; then
      add_finding proc.shell_from_daemon high "$pid" "$comm" "$exe" \
        "Shell spawned by network daemon (parent: $pcomm, pid $ppid)"
    fi
  fi

  if [[ "$uid" == "0" && "$exe" != *" (deleted)" ]]; then
    in_system_dir=0
    for prefix in "${SYSTEM_PREFIXES[@]}"; do
      [[ "$path" == "$prefix"* ]] && in_system_dir=1 && break
    done
    if [[ "$in_system_dir" -eq 0 ]]; then
      add_finding proc.root_unexpected medium "$pid" "$comm" "$exe" \
        "Root process runs outside system directories"
    fi
  fi

  if [[ "$PACKAGE_CHECK" -eq 1 && "$exe" != *" (deleted)" && "$path" != /snap/* ]]; then
    owned=1
    case "$PM" in
      apt) dpkg -S "$path" >/dev/null 2>&1 || owned=0 ;;
      pacman) pacman -Qo "$path" >/dev/null 2>&1 || owned=0 ;;
      *) owned=1 ;; # unknown PM: skip ownership check
    esac
    if [[ "$owned" -eq 0 ]]; then
      add_finding proc.unowned_exec medium "$pid" "$comm" "$exe" \
        "Binary is not owned by any installed package"
    fi
  fi
done
echo "Checked $checked processes"

# ---------- Listening sockets ----------
if [[ "$LISTENER_CHECK" -eq 1 ]]; then
  if command -v ss >/dev/null 2>&1; then
    while IFS= read -r line; do
      [[ "$line" == *'users:(('* ]] || continue
      lcomm="$(printf '%s\n' "$line" | sed -n 's/.*users:(("\([^"]*\)".*/\1/p')"
      lpid="$(printf '%s\n' "$line" | sed -n 's/.*pid=\([0-9]*\).*/\1/p')"
      [[ -n "$lcomm" ]] || continue
      lexe=""
      if [[ -n "$lpid" ]]; then
        read_proc_link lexe "$PROC_ROOT/$lpid/exe" || lexe=""
      fi
      # An expected name, like a name entry of the allowlist, stands for the
      # program of that file name in a directory only root can write.
      if in_list "$lcomm" "$EXPECTED_LISTENERS" && trusted_name "$lcomm" "$lexe"; then
        continue
      fi
      is_allowlisted "$lexe" "$lcomm" && continue
      addr="$(printf '%s\n' "$line" | awk '{print $5}')"
      add_finding proc.unexpected_listener medium "${lpid:-?}" "$lcomm" "$lexe" \
        "Unexpected listening socket on $addr"
    done < <(ss -tulpnH 2>/dev/null || ss -tulpn 2>/dev/null || true)
  else
    warn "ss not found; skipping listener check"
  fi
fi

# ---------- Emit JSON ----------
python3 - "$JSON_OUT" "$FINDINGS" "$checked" <<'PY'
import json, sys

out_path, findings_path, checked = sys.argv[1], sys.argv[2], int(sys.argv[3])
titles = {
    "proc.tmp_exec": "Executable in world-writable directory",
    "proc.deleted_exec": "Deleted executable still running",
    "proc.shell_from_daemon": "Shell spawned by network daemon",
    "proc.root_unexpected": "Root process outside system directories",
    "proc.unowned_exec": "Binary not owned by any package",
    "proc.unexpected_listener": "Unexpected listening socket",
    "proc.control_characters": "Control characters in process name or path",
}
SHORT = {"\\": "\\\\", "\t": "\\t", "\n": "\\n", "\r": "\\r"}


def shown(raw):
    """A field as text without control characters and without bytes that
    are not UTF-8: a backslash becomes two, tab, newline and carriage
    return \\t, \\n and \\r, any other C0 or DEL byte and any byte that is
    not UTF-8 \\xNN, a C1 character \\u00NN."""
    out = []
    for ch in raw.decode("utf-8", "surrogateescape"):
        cp = ord(ch)
        if ch in SHORT:
            out.append(SHORT[ch])
        elif cp < 0x20 or cp == 0x7F:
            out.append(f"\\x{cp:02x}")
        elif 0xDC80 <= cp <= 0xDCFF:
            out.append(f"\\x{cp - 0xDC00:02x}")
        elif 0x80 <= cp <= 0x9F:
            out.append(f"\\u{cp:04x}")
        else:
            out.append(ch)
    return "".join(out)


with open(findings_path, "rb") as f:
    fields = f.read().split(b"\0")[:-1]
if len(fields) % 6:
    sys.exit("findings file does not hold whole rows of six fields")
findings = []
for i in range(0, len(fields), 6):
    fid, severity, pid, comm, exe, detail = (shown(x) for x in fields[i:i + 6])
    findings.append({
        "id": fid,
        "title": titles.get(fid, fid),
        "severity": severity,
        "status": "unfixed",
        "source": "processes",
        "pid": pid,
        "comm": comm,
        "exe": exe,
        "detail": detail,
    })
doc = {"source": "processes", "checked": checked, "findings": findings}
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(doc, f, ensure_ascii=False, indent=2)
PY

if [[ "$finding_count" -gt 0 ]]; then
  warn "$finding_count finding(s); JSON written to: $JSON_OUT"
  exit 1
fi
ok "No suspicious processes found; JSON written to: $JSON_OUT"
exit 0
