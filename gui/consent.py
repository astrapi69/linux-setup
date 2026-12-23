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

__all__ = [
    "FIX_DESCRIPTIONS",
    "format_applied",
    "format_apply_all_plan",
    "format_fix_plan",
    "format_plan",
    "harden_review_texts",
]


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
