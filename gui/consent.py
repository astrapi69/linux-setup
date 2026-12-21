"""Plan/consent formatting for the GUI (issue #86).

Qt-free so the formatting logic is testable without PySide6. The GUI
shows format_plan() BEFORE applying root changes and format_applied()
after the run, so the user always sees what will happen / what happened.
"""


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
    status = "ok" if ok else f"failed (rc={meta.get('returncode', '?')})"
    lines = [
        f"Mode: {meta.get('mode', '?')} | Profile: {meta.get('profile', '?')}",
        f"Status: {status}",
        f"Findings: {len(findings)}",
    ]
    for f in findings[:20]:
        lines.append(f"  [{f.get('severity', '?').upper()}] {f.get('title', '?')}")
    if len(findings) > 20:
        lines.append(f"  … and {len(findings) - 20} more (see the full report)")
    art = meta.get("artifacts", {})
    if art.get("report_md"):
        lines.append(f"Report: {art['report_md']}")
    if meta.get("error"):
        lines.append(f"Error: {meta['error']}")
    return "\n".join(lines)
