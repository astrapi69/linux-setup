"""Texts that show a plan, a fix and a run's outcome (issues #86, #113, #146).

The same for every interface: the CLI prints them, the GUI shows them in
its consent dialogs (gui/consent.py). The GUI shows format_plan() before
root changes are applied and format_applied() after the run, so the user
always sees what will happen and what happened. format_run_report() is the
backend's Markdown report of a run, which the services store.
"""

from .fixes import FIXES, UNKNOWN_FIX_DESCRIPTION


def format_fix_plan(fix_id):
    """Consent text for a targeted fix (issue #113)."""
    fix = FIXES.get(fix_id)
    desc = fix["description"] if fix else UNKNOWN_FIX_DESCRIPTION
    return (
        f"Fix: {fix_id}\n\n{desc}\n\n"
        "Nothing has been changed yet. Confirm to apply (authentication required)."
    )


def format_plan(plan):
    """Human-readable preview of a plan dict from Preview/plan mode."""
    if plan.get("error"):
        return f"Preview failed: {plan['error']}\n{plan.get('stderr', '')}".rstrip()
    lines = [
        f"Profile: {plan.get('profile', '?')}",
        "",
        "The following changes will be applied with root privileges:",
        "",
    ]
    groups = {}
    for a in plan.get("actions", []):
        groups.setdefault(a.get("type", "other"), []).append(a)
    for t in sorted(groups):
        lines.append(f"{t.upper()}:")
        for a in groups[t]:
            detail = f" — {a['detail']}" if a.get("detail") else ""
            lines.append(f"  [{a.get('action', '?')}] {a.get('target', '?')}{detail}")
            # What the action means for the user, in words, on its own line.
            if a.get("note"):
                lines.append(f"    Note: {a['note']}")
        lines.append("")
    if not groups:
        lines.append("  (nothing to do — system already matches the profile)")
        lines.append("")
    lines.append("Nothing has been changed yet. Confirm to apply (authentication required).")
    return "\n".join(lines)


def format_applied(meta):
    """Human-readable outcome report after a harden/fix run."""
    ok = meta.get("ok", False)
    findings = meta.get("findings", [])
    is_fix = meta.get("mode") == "fix"
    rc = meta.get("returncode")
    if ok:
        status = "ok"
    elif isinstance(rc, int) and rc != 0:
        status = f"failed (rc={rc})"
    else:
        # A fix that was not applied exits 0: no return code to show.
        status = "failed"
    lines = [
        f"Mode: {meta.get('mode', '?')} | Profile: {meta.get('profile', '?')}",
        f"Status: {status}",
    ]
    if is_fix:
        lines.append(f"Fix: {meta.get('fix_id', meta.get('profile', '?'))}")
        if meta.get("fix_note"):
            lines.append(f"Note: {meta['fix_note']}")
    else:
        lines.append(f"Findings: {len(findings)}")
        for f in findings[:20]:
            lines.append(f"  [{f.get('severity', '?').upper()}] {f.get('title', '?')}")
        if len(findings) > 20:
            lines.append(f"  … and {len(findings) - 20} more (see the full report)")
    art = meta.get("artifacts", {})
    if art.get("report_md"):
        lines.append(f"Report: {art['report_md']}")
    reason = meta.get("error") or meta.get("fix_error")
    if reason:
        lines.append(f"Error: {reason}")
    return "\n".join(lines)


def format_run_report(meta, report_path):
    """The backend's Markdown report of a run (issue #10), stored at report_path.

    meta is what run_provision returns. A finding that is not an object
    raises AttributeError: the caller records that the report could not
    be written.
    """
    ok_str = "ok" if meta["ok"] else f"failed (rc={meta['returncode']})"
    lines = [
        "# Linux-Setup Security Report",
        "",
        f"**Generated:** {meta['ts']}",
        f"**Mode:** {meta['mode']}",
        f"**Profile:** {meta['profile']}",
        f"**Quick:** {meta['quick']}",
        f"**Status:** {ok_str}",
        "",
        "## Artifacts",
        "",
        f"- Log: {meta['artifacts']['log']}",
        f"- JSON: {meta['artifacts']['json'] or 'n/a'}",
        f"- Report (this file): {report_path}",
        "",
        "## Findings",
        "",
    ]
    if meta["findings"]:
        for finding in meta["findings"]:
            lines.append(
                f"- **[{finding.get('severity','?').upper()}]** "
                f"{finding.get('title','?')} (`{finding.get('id','?')}`)"
            )
    else:
        lines.append("- No findings recorded.")
    lines.append("")
    return "\n".join(lines)
