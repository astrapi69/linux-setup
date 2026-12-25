"""What a finding and a check report are (issues #58, #146).

Every producer writes a finding with the same five fields: the run of
provision-security.sh (its own findings, among them harden's
ssh.baseline_not_applied with a detail, Lynis' and the merged baseline
and process checks), verify-security-json.sh, verify-processes.sh,
check-aide.sh and compliance-scan.sh. Some add fields of their own.
Fields this model does not name are allowed: a producer may add one
before the model knows it. tests/python/test_validation_findings.py binds
the model to every producer.
"""

# Field -> type. Every finding has them; id and source are never empty.
FINDING_FIELDS = {
    "id": str,
    "title": str,
    "severity": str,
    "status": str,
    "source": str,
}
NON_EMPTY_FINDING_FIELDS = ("id", "source")

# Fields some producers add: detail and solution (Lynis, the AIDE and
# OpenSCAP checks, the Falco alerts of verify-security-json.sh), detail (the
# baseline check's ssh.kbd_interactive_with_pam and ssh.config_unreadable),
# pid, comm and exe (the process check).
OPTIONAL_FINDING_FIELDS = {
    "detail": str,
    "solution": str,
    "pid": str,
    "comm": str,
    "exe": str,
}

SEVERITIES = ("info", "low", "medium", "high")
STATUSES = ("ok", "unfixed")

# A check report as the backend returns it: the script's document
# (verify-processes.sh, check-aide.sh, compliance-scan.sh), with the
# script's output added (and, for check-aide.sh and compliance-scan.sh,
# its exit code), or the backend's error document when the script left
# none. Only the findings list is always there.
REPORT_FIELDS = {
    "findings": list,
}
OPTIONAL_REPORT_FIELDS = {
    "source": str,
    "checked": int,
    "rules_evaluated": int,
    "error": str,
    "output": str,
    "returncode": int,
    "stderr": str,
}
