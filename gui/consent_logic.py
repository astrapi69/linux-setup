"""Which GUI action asks before it starts (issues #86, #88).

Two kinds of action:

- An action that changes the machine (Apply Fix, Apply All Fixes, Apply
  All Safe Fixes, a restore, a change of a system setting) always shows
  what it will change and asks. That is issue #86, and no setting
  switches it off: the window shows those dialogs without asking this
  module, and asks_first() is true for any action that is not in
  READ_ONLY, whatever the settings hold.
- An action that changes no configuration (READ_ONLY: the two audits,
  the process check, the AIDE check, the compliance scan) shows what will
  run and asks only while the user setting consent.preview_readonly is on
  (issue #88, on by default). Switched off, it starts at once.

The window reads the user settings at each click and follows what
asks_first() says. Qt-free, so that CI, which installs no PySide6, can
test it.
"""

from dataclasses import dataclass

from backend.core.settings_schema import USER_DEFAULTS

from . import audit_actions

PREVIEW_SETTING = "consent.preview_readonly"


@dataclass(frozen=True)
class ReadOnlyAction:
    """An action that changes no configuration.

    title: the title of its preview dialog, the text of its button.
    runs: what runs, in words; {profile} stands for the default profile.
    """

    title: str
    runs: str


_AUDIT_WRITES = ("It changes no configuration: it writes the run's log, JSON and "
                 "reports, and installs jq first if it is missing.")

READ_ONLY = {
    "quick_audit": ReadOnlyAction(
        title=audit_actions.QUICK.label,
        runs=("The daemon runs provision-security.sh audit --quick as root, with "
              "the profile {profile}: packages, services, Falco rules, the sysctl "
              "and SSH baselines, automatic updates, AppArmor and the AIDE "
              "database, then Lynis and the process check. chkrootkit is left "
              "out; Run Full Audit runs it.\n" + _AUDIT_WRITES),
    ),
    "full_audit": ReadOnlyAction(
        title=audit_actions.FULL.label,
        runs=("The daemon runs provision-security.sh audit as root, with the "
              "profile {profile}: everything the quick audit runs, and chkrootkit, "
              "which the script stops after 120 seconds, so it can take up to "
              "about two minutes longer.\n" + _AUDIT_WRITES),
    ),
    "process_check": ReadOnlyAction(
        title="Check Processes",
        runs=("The daemon runs verify-processes.sh as root: a snapshot of the "
              "running processes, checked against the process allowlist and the "
              "expected listeners from Settings. It changes nothing; its findings "
              "are informational."),
    ),
    "aide_check": ReadOnlyAction(
        title="AIDE Check",
        runs=("The daemon runs check-aide.sh as root, which runs aide --check: it "
              "compares the file system with the AIDE baseline and can take a "
              "while. It changes nothing; the baseline stays as it is."),
    ),
    "compliance_scan": ReadOnlyAction(
        title="Compliance Scan",
        runs=("The daemon runs compliance-scan.sh as root: an OpenSCAP scan "
              "(oscap xccdf eval) with a CIS profile of your distribution's "
              "datastream. It can take a while. It changes nothing; failed rules "
              "become informational findings."),
    ),
}


def asks_first(action, user_settings):
    """True when the action must show what it runs and ask before it starts.

    Only an action of READ_ONLY may start at once, and only when the user
    settings hold consent.preview_readonly as False. Any other action, an
    unknown one included, asks; so does a read-only one when the settings
    could not be read (None) or hold no such value (the default is on).
    """
    if action not in READ_ONLY or not isinstance(user_settings, dict):
        return True
    return user_settings.get(PREVIEW_SETTING, USER_DEFAULTS[PREVIEW_SETTING]) is not False


def read_only_preview(action, profile):
    """The text of the dialog shown before a read-only action starts."""
    return (
        f"{READ_ONLY[action].runs.format(profile=profile)}\n\n"
        "The daemon may ask for authentication first.\n\n"
        "Run it now?\n\n"
        "Settings, General, \"Preview before read-only actions\" switches this "
        "question off. Actions that change the system always ask."
    )
