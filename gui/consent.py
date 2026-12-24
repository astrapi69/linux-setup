"""Plan/consent formatting for the GUI (issue #86).

Qt-free so the formatting logic is testable without PySide6. The GUI
shows format_plan() BEFORE applying root changes and format_applied()
after the run, so the user always sees what will happen / what happened.
Those texts and the fix texts are the backend's (backend/core/texts.py),
the same the CLI prints; the two below are the GUI's own.
"""

from backend.core.fixes import FIXES
from backend.core.texts import format_applied, format_fix_plan, format_plan

# What each targeted fix changes (issue #113), shown before consent.
FIX_DESCRIPTIONS = {fix_id: fix["description"] for fix_id, fix in FIXES.items()}

SSH_PASSWORD_FIX = "ssh.password_auth_enabled"
# Apply All Fixes never agrees to the SSH password fix without key login:
# the fix handler leaves it out then, and its result says why.
APPLY_ALL_SSH_FIX_NOTE = (
    f"{SSH_PASSWORD_FIX} is applied only when the key login check confirms "
    "that you can log in over SSH with a key. Otherwise it is left out, and "
    "its result gives the check's answer and how to apply it deliberately."
)

__all__ = [
    "FIX_DESCRIPTIONS",
    "format_applied",
    "format_apply_all_plan",
    "format_fix_plan",
    "format_plan",
    "harden_review_texts",
]


def _backup_note(fix_id):
    """Whether the fix backs up a file first, as the fix catalog says."""
    fix = FIXES.get(fix_id)
    if fix is None:
        return "no handler is known; changes nothing"
    return "backs up each file it changes first" if fix["backup"] else "makes no backup"


def format_apply_all_plan(fixable):
    """Consent text for 'Apply All Fixes': each fix with whether it backs up
    first, from the fix catalog (backend/core/fixes.py); what each fix does
    is in its own plan. With the SSH password fix among them, the note that
    Apply All Fixes never agrees to it without key login."""
    listing = "\n".join(
        f"- {f['id']}: {f.get('title', '')} ({_backup_note(f['id'])})" for f in fixable
    )
    text = (
        f"Apply {len(fixable)} fix(es) with root privileges?\n\n{listing}\n\n"
        "Each fix is reported as applied or not applied."
    )
    if any(FIXES.get(f["id"], {}).get("backup") for f in fixable):
        text += " Backups are kept in /var/backups/linux-setup."
    if any(f.get("id") == SSH_PASSWORD_FIX for f in fixable):
        text += f"\n\n{APPLY_ALL_SSH_FIX_NOTE}"
    return text


def harden_review_texts(plan):
    """(header, body) of the harden consent dialog, both visible at once.

    The body is the full plan: the user sees every change before agreeing,
    without opening a details section (issue #86).
    """
    return "Review the planned changes. Nothing has been applied yet.", format_plan(plan)
