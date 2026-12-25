#!/usr/bin/env bash
set -euo pipefail

# check-aide.sh — run an AIDE integrity check and emit findings as JSON
# in the shared schema (issue #75).
#
# Usage:
#   bash scripts/check-aide.sh [--update] [--json-out PATH]
#
# AIDE_BIN overrides the aide binary (test seam).
# Exit codes: 0 = no differences, 1 = differences found, 3 = aide missing,
# 4 = not run: the baseline is being renewed (see the lock below).

# Root runs (weekly timer) write system-wide so user-side verify/GUI can
# read the results (issue #112); user runs keep the home path.
if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
  JSON_OUT="${LS_AIDE_SYSTEM_REPORT:-/var/lib/linux-setup/reports/aide_report.json}"
else
  JSON_OUT="${HOME}/tmp/linux_setup_aide_report.json"
fi
# --update runs "aide --update" instead of "aide --check": the same report,
# and the new database is written as well (install-aide.sh --renew uses it
# to record the changes it accepts in one filesystem scan).
AIDE_ACTION="--check"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --json-out)
      if [[ -n "${2:-}" ]]; then JSON_OUT="$2"; shift; fi
      ;;
    --update) AIDE_ACTION="--update" ;;
  esac
  shift
done
mkdir -p -- "$(dirname -- "$JSON_OUT")"

AIDE_BIN="${AIDE_BIN:-aide}"
if ! command -v "$AIDE_BIN" >/dev/null 2>&1; then
  echo "aide not found; install it with scripts/install-aide.sh" >&2
  exit 3
fi

# A check as root does not run while install-aide.sh renews the baseline,
# which harden does at its end: it holds this lock for that time (AIDE_LOCK
# in common.sh, the same path; this script stands alone in the timer's
# directory). The check does not wait for it, writes no report and leaves
# the last one as it is (exit 4). install-aide.sh runs --update itself,
# under its lock. LS_AIDE_LOCK is the seam of the path.
AIDE_LOCK="${LS_AIDE_LOCK:-/run/linux-setup-aide.lock}"
if [[ "$AIDE_ACTION" == "--check" && ${EUID:-$(id -u)} -eq 0 ]] && command -v flock >/dev/null 2>&1; then
  exec 9>"$AIDE_LOCK"
  if ! flock -n 9; then
    echo "harden is renewing the AIDE baseline right now: this check did not run, and the last report stays; run it again when harden has finished" >&2
    exit 4
  fi
fi

# aide exits non-zero when differences are found; capture either way.
# Explicit --config: default config resolution differs across versions (#140).
OUTPUT="$("$AIDE_BIN" --config "${LS_AIDE_CONF:-/etc/aide/aide.conf}" "$AIDE_ACTION" 2>&1 || true)"

TMPDIR="$(mktemp -d)"
cleanup() { rm -rf -- "$TMPDIR"; }
trap cleanup EXIT
printf '%s' "$OUTPUT" > "$TMPDIR/aide_output.txt"

python3 - "$JSON_OUT" "$TMPDIR" <<'PY'
import json, re, sys

out_path, tmpdir = sys.argv[1], sys.argv[2]
with open(f"{tmpdir}/aide_output.txt", encoding="utf-8", errors="replace") as f:
    output = f.read()

findings = []
if "found NO differences" in output:
    pass
elif "found differences" in output:
    counts = {}
    for label in ("Added", "Removed", "Changed"):
        m = re.search(rf"{label} entries:\s*(\d+)", output)
        counts[label.lower()] = m.group(1) if m else "?"
    detail = ", ".join(f"{k}: {v}" for k, v in counts.items())
    findings.append({
        "id": "aide.changes_detected",
        "title": "AIDE found filesystem changes",
        "severity": "high",
        "status": "unfixed",
        "source": "aide",
        "detail": detail,
    })
else:
    findings.append({
        "id": "aide.check_failed",
        "title": "AIDE check produced no recognizable result",
        "severity": "medium",
        "status": "unfixed",
        "source": "aide",
        "detail": output[:200],
    })

doc = {"source": "aide", "findings": findings}
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(doc, f, ensure_ascii=False, indent=2)
PY

if grep -q '"aide.changes_detected"\|"aide.check_failed"' "$JSON_OUT"; then
  exit 1
fi
exit 0
