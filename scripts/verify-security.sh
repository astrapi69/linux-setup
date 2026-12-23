#!/usr/bin/env bash
set -euo pipefail

# verify-security.sh — human-readable security verification.
# Delegates to verify-security-json.sh so the scheduled daily run covers
# the FULL check set (single source of checks, issue #111), then renders
# a findings summary. Root runs (timer) write the JSON report system-wide
# so user-side tools can read it (issue #112).

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
  JSON_OUT="${LS_SECURITY_REPORT:-/var/lib/linux-setup/reports/security_report.json}"
else
  JSON_OUT="${LS_SECURITY_REPORT:-${HOME}/tmp/linux_setup_security_report.json}"
fi

# The JSON script exits 1 for "findings", but a script that dies early
# (a missing library, a failed command under set -e) exits 1 too. Only a
# report written by THIS run tells them apart, so a marker file taken before
# the run is compared with the report afterwards.
RUN_MARKER="$(mktemp)"
trap 'rm -f -- "$RUN_MARKER"' EXIT

rc=0
bash "$SCRIPT_DIR/verify-security-json.sh" --json-out "$JSON_OUT" || rc=$?

if [[ "$rc" -le 1 ]] && ! [[ -s "$JSON_OUT" && "$JSON_OUT" -nt "$RUN_MARKER" ]]; then
  echo "verify-security-json.sh did not write a fresh report ($JSON_OUT); the verification failed." >&2
  exit 2
fi

echo
echo "== Findings summary =="
if command -v jq >/dev/null 2>&1 && [[ -s "$JSON_OUT" ]]; then
  jq -r '.findings[] | "- [\(.severity | ascii_upcase)] \(.title) (\(.id))"' "$JSON_OUT" || true
else
  echo "(no findings data)"
fi

# An audit that finds problems is a SUCCESSFUL audit (issue #133):
# findings belong in the report, not in the service exit code. The JSON
# script keeps its 1-on-findings semantics for CI pipelines.
if [[ "$rc" -gt 1 ]]; then
  exit "$rc"
fi
exit 0
