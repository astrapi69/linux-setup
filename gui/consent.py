"""Plan/consent formatting for the GUI (issue #86).

Qt-free so the formatting logic is testable without PySide6. The GUI
shows format_plan() BEFORE applying root changes and format_applied()
after the run, so the user always sees what will happen / what happened.
"""

# What each targeted fix changes (issue #113) — shown before consent.
FIX_DESCRIPTIONS = {
    "ssh.password_auth_enabled": (
        "Disables SSH password authentication (PasswordAuthentication no) "
        "in /etc/ssh/sshd_config. A backup is created first; the config is "
        "validated with sshd -t and restored on failure. sshd is reloaded "
        "and the fix reported as applied only when the effective "
        "configuration (sshd -T) then has password authentication off. "
        "When another file of the sshd configuration, such as a drop-in in "
        "/etc/ssh/sshd_config.d, keeps it on, sshd_config is restored, sshd "
        "is not reloaded and the fix is reported as not applied, naming "
        "that drop-in."
    ),
    "firewall.disabled": (
        "Adds a UFW rule for the port the SSH server listens on, then "
        "enables the UFW firewall (ufw --force enable). When the rule "
        "cannot be added, the firewall is not enabled. Existing UFW rules "
        "are kept. No backup is made."
    ),
    "lynis.KRNL-5830": (
        "Notes that a reboot is required to apply kernel security patches. "
        "No configuration is changed."
    ),
}


def format_fix_plan(fix_id):
    """Consent text for a targeted fix (issue #113)."""
    desc = FIX_DESCRIPTIONS.get(
        fix_id,
        "No handler is known for this fix. It would be reported as not "
        "applied and changes nothing.",
    )
    return (
        f"Fix: {fix_id}\n\n{desc}\n\n"
        "Nothing has been changed yet. Confirm to apply (authentication required)."
    )


def format_apply_all_plan(fixable):
    """Consent text for 'Apply All Fixes' (what each fix does is in its own plan)."""
    listing = "\n".join(f"- {f['id']}: {f.get('title', '')}" for f in fixable)
    return (
        f"Apply {len(fixable)} fix(es) with root privileges?\n\n{listing}\n\n"
        "Each fix is reported as applied or not applied. Config changes of the "
        "SSH fix are backed up and validated first; the firewall fix makes no "
        "backup."
    )


def harden_review_texts(plan):
    """(header, body) of the harden consent dialog, both visible at once.

    The body is the full plan: the user sees every change before agreeing,
    without opening a details section (issue #86).
    """
    return "Review the planned changes. Nothing has been applied yet.", format_plan(plan)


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
