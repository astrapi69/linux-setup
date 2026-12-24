"""What the GUI does when a run it started has ended (issue #88). Qt-free.

Two user settings act here, read when the run has ended, so a change saved
in Settings counts from the next end of a run:

- notifications.enabled (on by default): the desktop shows a notification
  with the outcome in one line (outcome_line): what ran, how many findings
  of which highest severity, or that it failed.
- report.auto_open (off by default): when the run left a report, the
  window opens it with the desktop's own handler. Only the user's copy
  that provision-security.sh writes is opened (user_report_path, from the
  home of the user the GUI runs as), never a path from the daemon's reply,
  and only when it is a regular file written at or after the run's start;
  otherwise nothing opens and the output log says why (report_to_open).

A run is named by the BackendClient method the window called for it
(gui/main_window.py, _follow). Apply All Fixes is one run of several fix
calls: the window reports its end once, with batch_line.
"""

import os
import pwd
import stat

from backend.core.findings import SEVERITIES
from backend.core.settings_schema import USER_DEFAULTS

from . import findings_logic

NOTIFY_SETTING = "notifications.enabled"
AUTO_OPEN_SETTING = "report.auto_open"

# The client calls whose end is the end of a run the user started, with the
# name the notification gives each.
RUNS = {
    "audit": "Audit",
    "harden": "Apply All Safe Fixes",
    "fix": "Fix",
    "process_check": "Process check",
    "aide_check": "AIDE check",
    "compliance_scan": "Compliance scan",
    "restore_backup": "Restore",
}

# Client calls the window follows that end no run of their own: the preview
# is the first step of Apply All Safe Fixes, whose consent dialog follows it.
NOT_RUNS = ("preview",)

# The runs that leave a report: provision-security.sh writes the user's
# copy in audit, harden and fix (write_report_copy); the checks and the
# restore write none.
LEAVE_A_REPORT = ("audit", "harden", "fix")

# The copy's place below the user's home (provision-security.sh, SUMMARY_MD).
REPORT_IN_HOME = ("linux-setup-report", "latest.md")

# Seconds a report may seem older than the run's start and still count as
# the run's own: file systems keep modification times at a coarser step
# than the clock the start is taken from.
CLOCK_STEP_SEC = 1.0

LINE_MAX = 200


def run_of(call):
    """The run a pending client call is for: the name of its BackendClient method.

    call is the coroutine of the method, as the window hands it to _follow.
    """
    return getattr(call, "__name__", "")


def _setting(user_settings, key):
    """The setting's value, its default when the settings could not be read."""
    if not isinstance(user_settings, dict):
        return USER_DEFAULTS[key]
    value = user_settings.get(key, USER_DEFAULTS[key])
    return value if isinstance(value, bool) else USER_DEFAULTS[key]


def notifies(run, user_settings):
    """True when the end of this run is to be shown as a notification."""
    return run in RUNS and _setting(user_settings, NOTIFY_SETTING) is True


def _short(text):
    text = " ".join(str(text).split())
    return text if len(text) <= LINE_MAX else text[:LINE_MAX - 3] + "..."


def _error_text(error):
    """A D-Bus error's text, else the exception's, else its type."""
    text = getattr(error, "text", None)
    if isinstance(text, str) and text:
        return text
    return str(error) or type(error).__name__


def _findings_text(findings):
    if not findings:
        return "no findings"
    found = {str(f.get("severity", "")).lower() for f in findings if isinstance(f, dict)}
    known = [s for s in SEVERITIES if s in found]
    count = f"{len(findings)} finding" + ("" if len(findings) == 1 else "s")
    return f"{count}, highest severity {known[-1]}" if known else count


def _failure(reply):
    reason = reply.get("fix_error") or reply.get("error")
    if reason:
        return str(reason)
    rc = reply.get("returncode")
    if isinstance(rc, int) and rc != 0:
        return f"return code {rc}"
    return "no reason recorded"


def outcome_line(run, reply=None, error=None):
    """The outcome of a run in one line (the notification's text).

    reply is what the call returned, error what it raised instead.
    """
    name = RUNS.get(run, run)
    if run == "audit" and isinstance(reply, dict) and isinstance(reply.get("quick"), bool):
        name = "Quick audit" if reply["quick"] else "Full audit"
    if error is not None:
        return _short(f"{name} failed: {_error_text(error)}")
    if not isinstance(reply, dict):
        return _short(f"{name} failed: no result")
    if run == "fix":
        fix_id = reply.get("fix_id") or "?"
        return _short(findings_logic.fix_outcome(fix_id, reply)[1])
    if run == "restore_backup":
        if reply.get("ok") is True:
            return _short(f"{name} finished")
        return _short(f"{name} failed: {_failure(reply)}")
    if run in ("audit", "harden"):
        if reply.get("ok") is not True:
            return _short(f"{name} failed: {_failure(reply)}")
    elif reply.get("error"):
        return _short(f"{name} failed: {reply['error']}")
    findings = reply.get("findings")
    if not isinstance(findings, list):
        return _short(f"{name} finished, findings unknown")
    return _short(f"{name} finished: {_findings_text(findings)}")


def batch_line(outcomes):
    """The outcome of Apply All Fixes in one line.

    outcomes: [(fix_id, applied, message), ...] as the window collects them.
    """
    applied = sum(1 for o in outcomes if o[1])
    if not applied:
        return _short(f"Apply All Fixes failed: none of {len(outcomes)} applied")
    return _short(f"Apply All Fixes finished: {applied} of {len(outcomes)} applied")


def home_of(uid):
    """The home the passwd database gives uid, as provision-security.sh takes
    it (getent passwd), or None when uid has no entry."""
    try:
        return pwd.getpwuid(uid).pw_dir
    except KeyError:
        return None


def user_report_path(home):
    """The user's copy of the run report, below the home the GUI's user has;
    None without a home."""
    if not home:
        return None
    return os.path.join(home, *REPORT_IN_HOME)


def report_state(path):
    """os.lstat of the path, or None when there is nothing at it."""
    if path is None:
        return None
    try:
        return os.lstat(path)
    except OSError:
        return None


def report_to_open(run, user_settings, path, state, started):
    """(open, note) for the end of a run.

    open is True when the window is to open path. note is the line for the
    output log when the user wants the report opened and it is not, else
    None. path is user_report_path's; state its report_state, taken after
    the run; started the time (time.time()) the run started at.
    """
    if run not in LEAVE_A_REPORT or _setting(user_settings, AUTO_OPEN_SETTING) is not True:
        return False, None
    if path is None:
        return False, "Report not opened: the user the GUI runs as has no home in the passwd database."
    if state is None:
        return False, f"Report not opened: {path} is not there."
    if not stat.S_ISREG(state.st_mode):
        return False, f"Report not opened: {path} is not a regular file."
    if state.st_mtime < started - CLOCK_STEP_SEC:
        return False, f"Report not opened: this run did not write {path}."
    return True, None
