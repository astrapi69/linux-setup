"""Qt-free finding helpers for the GUI (issue #128).

Only findings with an implemented fix handler get an Apply Fix button;
everything else is informational and gets Details instead. The fixable
set is documented in docs/wiki/CLI-&-Script-Reference.md.
"""

# Fix ids implemented by provision-security.sh's fix handler.
FIXABLE_IDS = {
    "ssh.password_auth_enabled",
    "firewall.disabled",
    "lynis.KRNL-5830",
}


def is_fixable(finding_id):
    return finding_id in FIXABLE_IDS


def format_finding_details(finding):
    """Full detail text for the per-finding Details toggle."""
    lines = [
        f"ID:       {finding.get('id', '?')}",
        f"Title:    {finding.get('title', '?')}",
        f"Severity: {finding.get('severity', '?')}",
        f"Status:   {finding.get('status', '?')}",
        f"Source:   {finding.get('source', '?')}",
    ]
    for key in ("pid", "comm", "exe", "detail", "solution"):
        if finding.get(key):
            lines.append(f"{key.capitalize()}: {finding[key]}")
    if is_fixable(finding.get("id", "")):
        lines.append("Fix: available via Apply Fix (with consent).")
    else:
        lines.append("Fix: informational finding — no automatic fix; see the Hardening Guide.")
    return "\n".join(lines)


# --- What the dashboard and the fix flow may tell the user ---------------------
# The backend stores the last run (GetLatest) and returns each run's result
# with ok, mode, returncode and, for a fix, fix_id, fix_applied, fix_note,
# fix_error. These functions turn that into text; they never say more than
# the data says.

ALL_CLEAR = "No security findings. System looks good!"
NOT_REPORTED = "the fix was not reported as applied"


def _failure_reason(state):
    reason = state.get("fix_error") or state.get("error")
    if reason:
        return str(reason)
    rc = state.get("returncode")
    if isinstance(rc, int) and rc != 0:
        return f"return code {rc}"
    return "no reason recorded"


def empty_view_message(state):
    """Text for the dashboard when the stored run has no findings to show.

    The all-clear is allowed only for a completed audit or harden run
    (ok true) that recorded a findings list, and that list is empty.
    """
    if not isinstance(state, dict) or not state.get("mode"):
        return "No audit has been run yet. Run a quick audit to see the current state."
    mode = state["mode"]
    if mode == "fix":
        fix_id = state.get("fix_id") or state.get("profile") or "?"
        if state.get("ok") is True and state.get("fix_applied") is True:
            return (f"The last run was a fix ({fix_id}). "
                    "Run an audit to see the current state.")
        return (f"The last run was a fix ({fix_id}) and it was not applied: "
                f"{_failure_reason(state)}. Run an audit to see the current state.")
    if state.get("ok") is not True:
        return f"The last {mode} run failed: {_failure_reason(state)}. Run an audit again."
    if mode in ("audit", "harden"):
        if isinstance(state.get("findings"), list):
            return ALL_CLEAR
        return (f"The last {mode} run recorded no findings list, so the state is unknown. "
                "Run an audit again.")
    return f"The last run was {mode}. Run an audit to see the current state."


def last_run_status(state):
    """(text, good) for the status line after loading the stored last run."""
    if not isinstance(state, dict) or not state.get("mode"):
        return "No run yet", False
    mode = state["mode"]
    ts = state.get("ts", "unknown")
    if mode == "fix":
        fix_id = state.get("fix_id") or state.get("profile") or "?"
        if state.get("ok") is True and state.get("fix_applied") is True:
            return f"Last run: {ts} | fix {fix_id} applied", True
        return f"Last run: {ts} | fix {fix_id} not applied: {_failure_reason(state)}", False
    if state.get("ok") is not True:
        return f"Last run: {ts} | {mode} failed: {_failure_reason(state)}", False
    findings = state.get("findings")
    if isinstance(findings, list):
        return f"Last run: {ts} | {mode} | {len(findings)} findings", True
    return f"Last run: {ts} | {mode} | findings unknown", False


def fix_outcome(fix_id, result):
    """(applied, message) for the result of a fix run.

    A fix counts as applied only when the result says ok and fix_applied
    are both true; the script exits 0 also for a fix that was not applied.
    """
    if not isinstance(result, dict):
        return False, f"Fix {fix_id} was not applied: no result"
    if result.get("ok") is True and result.get("fix_applied") is True:
        note = result.get("fix_note")
        return True, f"Applied fix {fix_id}" + (f": {note}" if note else "")
    reason = result.get("fix_error") or result.get("error") or NOT_REPORTED
    return False, f"Fix {fix_id} was not applied: {reason}"


def fix_batch_summary(outcomes):
    """(text, any_applied) for [(fix_id, applied, message), ...]."""
    applied = [o for o in outcomes if o[1]]
    failed = [o for o in outcomes if not o[1]]
    text = f"Applied {len(applied)}/{len(outcomes)} fix(es)."
    if failed:
        text += " Not applied: " + "; ".join(o[2] for o in failed)
    return text, bool(applied)
