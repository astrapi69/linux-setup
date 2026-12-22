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
    for key in ("pid", "comm", "exe", "detail"):
        if finding.get(key):
            lines.append(f"{key.capitalize()}: {finding[key]}")
    if is_fixable(finding.get("id", "")):
        lines.append("Fix: available via Apply Fix (with consent).")
    else:
        lines.append("Fix: informational finding — no automatic fix; see the Hardening Guide.")
    return "\n".join(lines)
