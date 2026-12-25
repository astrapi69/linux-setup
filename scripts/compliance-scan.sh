#!/usr/bin/env bash
set -euo pipefail

# compliance-scan.sh - optional CIS/STIG compliance scan via OpenSCAP
# (issue #76). Runs `oscap xccdf eval` and parses the XCCDF results into
# the shared findings JSON schema (source: openscap).
#
# Usage:
#   bash scripts/compliance-scan.sh [--datastream DS] [--profile ID] [--json-out PATH]
#   bash scripts/compliance-scan.sh --parse-only RESULTS.xml [--json-out PATH]
#
# The datastream is the one of the running distribution release
# (ssg-ubuntu2404-ds.xml, ssg-debian12-ds.xml, ...) unless --datastream is given.
# --profile takes a full profile id, the short name of one in the datastream
# (cis_level1_server) or "cis", which means the CIS Level 1 Server profile
# (else Level 1 Workstation, else any CIS profile) of the datastream.
#
# Exit codes: 0 = rules were evaluated and all pass, 1 = failed or unevaluable
# rules found, 3 = usage/env error or no rule was evaluated at all
# (2 = unknown argument).

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./ssg-content.sh
source "${SCRIPT_DIR}/ssg-content.sh"

JSON_OUT="${HOME}/tmp/linux_setup_compliance_report.json"
PARSE_ONLY=""
DATASTREAM=""
PROFILE_ID="cis"
PROFILE_PREFIX="xccdf_org.ssgproject.content_profile_"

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
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import json, sys
json.dump({"source": "openscap", "error": sys.argv[1], "findings": []}, open(sys.argv[2], "w", encoding="utf-8"))' \
      "$1" "$JSON_OUT"
    echo >> "$JSON_OUT"
  fi
  echo "$1" >&2
  exit 3
}

if ! command -v python3 >/dev/null 2>&1; then
  emit_error "python3 not found; cannot write JSON."
fi

TMPDIR="$(mktemp -d)"
cleanup() { rm -rf -- "$TMPDIR"; }
trap cleanup EXIT

# resolve_profile: print the profile id to evaluate, or fail with a message.
resolve_profile() {
  local ds="$1" want="$2" ids cand
  ids="$(oscap info --profiles "$ds" | cut -d: -f1)" \
    || emit_error "Could not read the profiles of datastream $ds"
  if grep -qxF -- "$want" <<<"$ids"; then printf '%s' "$want"; return 0; fi
  if grep -qxF -- "${PROFILE_PREFIX}${want}" <<<"$ids"; then printf '%s' "${PROFILE_PREFIX}${want}"; return 0; fi
  if [[ "$want" == "cis" ]]; then
    for cand in cis_level1_server cis_level1_workstation cis; do
      if grep -qxF -- "${PROFILE_PREFIX}${cand}" <<<"$ids"; then printf '%s' "${PROFILE_PREFIX}${cand}"; return 0; fi
    done
  fi
  emit_error "Profile '$want' not found in datastream $ds; available: $(sed "s|^${PROFILE_PREFIX}||" <<<"$ids" | paste -sd' ' -)"
}

if [[ -n "$PARSE_ONLY" ]]; then
  RESULTS_XML="$PARSE_ONLY"
else
  if ! command -v oscap >/dev/null 2>&1; then
    emit_error "oscap not found; install it with scripts/install-openscap.sh"
  fi
  if [[ -z "$DATASTREAM" ]]; then
    DS_NAME="$(ssg_datastream_name)" \
      || emit_error "Cannot tell the distribution release from ${SSG_OS_RELEASE}; pass --datastream"
    DATASTREAM="${SSG_CONTENT_DIR}/${DS_NAME}"
    if [[ ! -f "$DATASTREAM" ]]; then
      emit_error "No SCAP datastream for $(ssg_os_label): expected ${DS_NAME} in ${SSG_CONTENT_DIR}; run scripts/install-openscap.sh (distribution packages only) or pass --datastream"
    fi
  fi
  PROFILE_ID="$(resolve_profile "$DATASTREAM" "$PROFILE_ID")"
  RESULTS_XML="$TMPDIR/results.xml"
  # oscap exits 2 when rules fail or are unknown, 1 on an evaluation error
  rc=0
  oscap xccdf eval --profile "$PROFILE_ID" --results "$RESULTS_XML" "$DATASTREAM" || rc=$?
  if [[ ! -f "$RESULTS_XML" ]]; then
    emit_error "No results file produced: $RESULTS_XML (oscap exit $rc)"
  fi
fi

if [[ ! -f "$RESULTS_XML" ]]; then
  emit_error "No results file produced: $RESULTS_XML"
fi

python3 -I - "$JSON_OUT" "$RESULTS_XML" <<'PY'
import json, sys, xml.etree.ElementTree as ET

out_path, results_path = sys.argv[1], sys.argv[2]
findings = []
counts = {}
parse_error = False


def local(tag):
    return tag.rsplit("}", 1)[-1]


try:
    root = ET.parse(results_path).getroot()
    for rr in root.iter():
        if local(rr.tag) != "rule-result":
            continue
        result_el = next((c for c in rr if local(c.tag) == "result"), None)
        value = (result_el.text or "").strip() if result_el is not None else ""
        counts[value] = counts.get(value, 0) + 1
        # XCCDF 1.2 result values: pass, fail, error, unknown, notapplicable,
        # notchecked, notselected, informational, fixed
        if value not in ("fail", "error", "unknown"):
            continue
        idref = rr.get("idref", "unknown")
        short = idref.split("_rule_")[-1]
        severity = rr.get("severity", "medium")
        if severity not in ("high", "medium", "low"):
            severity = "medium"
        if value == "fail":
            title = f"Compliance rule failed: {short}"
        else:
            title = f"Compliance rule could not be evaluated ({value}): {short}"
        findings.append({
            "id": f"openscap.{short}",
            "title": title,
            "severity": severity,
            "status": "unfixed",
            "source": "openscap",
            "detail": idref,
        })
except ET.ParseError as e:
    parse_error = True
    findings.append({
        "id": "openscap.parse_error",
        "title": "Could not parse XCCDF results",
        "severity": "medium",
        "status": "unfixed",
        "source": "openscap",
        "detail": str(e),
    })

evaluated = sum(counts.get(v, 0) for v in ("pass", "fail", "fixed", "error", "unknown"))
doc = {"source": "openscap", "findings": findings, "rules_evaluated": evaluated}
if evaluated == 0 and not parse_error:
    # notapplicable / notselected / notchecked only: nothing was checked, which
    # is not the same as compliant.
    doc["error"] = "No rule was evaluated (all results notapplicable, notselected or notchecked); the profile does not apply to this system."
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(doc, f, ensure_ascii=False, indent=2)
PY

if python3 -I -c 'import json,sys; sys.exit(1 if "error" in json.load(open(sys.argv[1])) else 0)' "$JSON_OUT"; then
  :
else
  python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["error"], file=sys.stderr)' "$JSON_OUT"
  exit 3
fi

if python3 -I -c 'import json,sys; sys.exit(0 if not json.load(open(sys.argv[1]))["findings"] else 1)' "$JSON_OUT"; then
  exit 0
fi
exit 1
