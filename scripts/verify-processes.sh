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

# ---------- Allowlist ----------
# One entry per line: exact exe path or comm name. '#' comments allowed.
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

is_allowlisted() {
  local exe="$1" comm="$2" entry
  for entry in "${allow_entries[@]}"; do
    [[ "$entry" == "$exe" || "$entry" == "$comm" ]] && return 0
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

# ---------- Findings accumulator (TSV: id, severity, pid, comm, exe, detail) ----------
TMPDIR="$(mktemp -d)"
cleanup() { rm -rf -- "$TMPDIR"; }
trap cleanup EXIT
FINDINGS="$TMPDIR/findings.tsv"
: >"$FINDINGS"

add_finding() {
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" "$6" >>"$FINDINGS"
}

# ---------- Snapshot /proc ----------
echo "== linux-setup process verification =="
checked=0
for pid_dir in "$PROC_ROOT"/[0-9]*; do
  [[ -d "$pid_dir" ]] || continue
  pid="${pid_dir##*/}"
  exe="$(readlink "$pid_dir/exe" 2>/dev/null || true)"
  # kernel threads have no exe
  [[ -n "$exe" ]] || continue
  comm="$(cat "$pid_dir/comm" 2>/dev/null || echo '?')"
  ppid="$(awk '/^PPid:/ {print $2}' "$pid_dir/status" 2>/dev/null || echo 0)"
  uid="$(awk '/^Uid:/ {print $2}' "$pid_dir/status" 2>/dev/null || echo 0)"
  checked=$((checked + 1))

  # strip the kernel's " (deleted)" suffix for path-based checks
  path="${exe% (deleted)}"

  if is_allowlisted "$exe" "$comm" || is_allowlisted "$path" "$comm"; then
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
    pcomm="$(cat "$PROC_ROOT/$ppid/comm" 2>/dev/null || echo '?')"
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
      in_list "$lcomm" "$EXPECTED_LISTENERS" && continue
      is_allowlisted "$lcomm" "$lcomm" && continue
      lexe=""
      [[ -n "$lpid" ]] && lexe="$(readlink "$PROC_ROOT/$lpid/exe" 2>/dev/null || true)"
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
}
findings = []
with open(findings_path, encoding="utf-8") as f:
    for line in f:
        parts = line.rstrip("\n").split("\t")
        if len(parts) != 6:
            continue
        fid, severity, pid, comm, exe, detail = parts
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

count="$(wc -l <"$FINDINGS")"
if [[ "$count" -gt 0 ]]; then
  warn "$count finding(s); JSON written to: $JSON_OUT"
  exit 1
fi
ok "No suspicious processes found; JSON written to: $JSON_OUT"
exit 0
