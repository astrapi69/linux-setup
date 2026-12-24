"""The GUI's two audit actions (issue #78).

Since issue #151 the scanners run only in an audit, and a quick audit
(--quick) leaves chkrootkit out (scripts/provision-security.sh). The CLI
runs either; so does the GUI, with one button each. Both go through the
daemon's Audit method, which takes the quick flag.

Qt-free, so that CI, which installs no PySide6, can test it.
"""

from dataclasses import dataclass


@dataclass(frozen=True)
class AuditAction:
    """One audit the GUI offers.

    label: the button's text. quick: the quick flag sent to Audit.
    progress: the text the window shows while it runs (_begin_action).
    name: how an error card names it ("<name> failed: ...").
    """

    label: str
    quick: bool
    progress: str
    name: str


QUICK = AuditAction(
    label="Run Quick Audit",
    quick=True,
    progress="Running quick audit",
    name="Quick audit",
)

# chkrootkit runs bounded to 120 seconds in the script (issue #147), on
# top of everything the quick audit runs.
FULL = AuditAction(
    label="Run Full Audit",
    quick=False,
    progress="Running full audit with chkrootkit (can take a few minutes)",
    name="Full audit",
)

ACTIONS = (QUICK, FULL)
