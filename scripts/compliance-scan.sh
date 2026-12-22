#!/usr/bin/env bash
set -euo pipefail

# compliance-scan.sh — optional CIS/STIG compliance scan via OpenSCAP
# (issue #76). Runs `oscap xccdf eval` and parses the XCCDF results into
# the shared findings JSON schema (source: openscap).
#
# Usage:
#   bash scripts/compliance-scan.sh [--datastream DS] [--profile ID] [--json-out PATH]
#   bash scripts/compliance-scan.sh --parse-only RESULTS.xml [--json-out PATH]
#
# Exit codes: 0 = all rules pass, 1 = failed rules found, 2/3 = usage/env error.

JSON_OUT="${HOME}/tmp/linux_setup_compliance_report.json"
PARSE_ONLY=""
DATASTREAM=""
PROFILE_ID="cis"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --parse-only) PARSE_ONLY="$2"; shift 2 ;;
    --datastream) DATASTREAM="$2"; shift 2 ;;
    --profile)    PROFILE_ID="$2"; shift 2 ;;
    --json-out)   JSON_OUT="$2"; shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done
mkdir -p -- "$(dirname -- "$JSON_OUT")"

emit_error() {
  printf '{"source":"openscap","error":"%s","findings":[]}\n' "$1" > "$JSON_OUT"
  echo "$1" >&2
  exit 3
}

if ! command -v python3 >/dev/null 2>&1; then
  emit_error "python3 not found; cannot write JSON."
fi

TMPDIR="$(mktemp -d)"
cleanup() { rm -rf -- "$TMPDIR"; }
trap cleanup EXIT

if [[ -n "$PARSE_ONLY" ]]; then
  RESULTS_XML="$PARSE_ONLY"
else
  if ! command -v oscap >/dev/null 2>&1; then
    emit_error "oscap not found; install it with scripts/install-openscap.sh"
  fi
  if [[ -z "$DATASTREAM" ]]; then
    DATASTREAM="$(ls /usr/share/xml/scap/ssg/content/*-ds.xml 2>/dev/null | head -1 || true)"
    if [[ -z "$DATASTREAM" ]]; then
      emit_error "No SCAP datastream found; run scripts/install-openscap.sh (downloads the content) or pass --datastream"
    fi
  fi
  RESULTS_XML="$TMPDIR/results.xml"
  # oscap exits 2 when rules fail; capture either way
  oscap xccdf eval --profile "$PROFILE_ID" --results "$RESULTS_XML" "$DATASTREAM" || true
fi

if [[ ! -f "$RESULTS_XML" ]]; then
  emit_error "No results file produced: $RESULTS_XML"
fi

python3 - "$JSON_OUT" "$RESULTS_XML" <<'PY'
import json, sys, xml.etree.ElementTree as ET

out_path, results_path = sys.argv[1], sys.argv[2]
findings = []
try:
    root = ET.parse(results_path).getroot()
    for rr in root.iter():
        if not rr.tag.endswith("}rule-result") and rr.tag != "rule-result":
            continue
        result_el = next((c for c in rr if c.tag.endswith("}result") or c.tag == "result"), None)
        if result_el is None or (result_el.text or "").strip() != "fail":
            continue
        idref = rr.get("idref", "unknown")
        short = idref.split("_rule_")[-1]
        severity = rr.get("severity", "medium")
        if severity not in ("high", "medium", "low"):
            severity = "medium"
        findings.append({
            "id": f"openscap.{short}",
            "title": f"Compliance rule failed: {short}",
            "severity": severity,
            "status": "unfixed",
            "source": "openscap",
            "detail": idref,
        })
except ET.ParseError as e:
    findings.append({
        "id": "openscap.parse_error",
        "title": "Could not parse XCCDF results",
        "severity": "medium",
        "status": "unfixed",
        "source": "openscap",
        "detail": str(e),
    })

doc = {"source": "openscap", "findings": findings}
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(doc, f, ensure_ascii=False, indent=2)
PY

if python3 -c 'import json,sys; sys.exit(0 if not json.load(open(sys.argv[1]))["findings"] else 1)' "$JSON_OUT"; then
  exit 0
fi
exit 1
