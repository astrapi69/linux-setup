"""What the GUI does when a run it started has ended: gui/run_end_logic.py (issue #88).

The window's wiring is bound in test_run_end_wiring.py; this file binds the
decisions: the notification's line, whether it is shown, and which report
is opened when.
"""

import inspect
import os
import pwd
import time
from pathlib import Path

import pytest
from dbus_next.errors import DBusError

from backend.core.settings_schema import USER_DEFAULTS
from gui import run_end_logic as logic
from gui.backend_client import BackendClient

REPO_ROOT = Path(__file__).resolve().parents[2]


def _coroutine(name):
    """A pending call of the client's method, with stand-in arguments."""
    method = getattr(BackendClient, name)
    params = list(inspect.signature(method).parameters.values())[1:]
    required = [p for p in params if p.default is inspect.Parameter.empty]
    args = [f"arg{i}" for i, p in enumerate(required)
            if p.kind in (p.POSITIONAL_ONLY, p.POSITIONAL_OR_KEYWORD)]
    kwargs = {p.name: None for p in required if p.kind is p.KEYWORD_ONLY}
    return method(BackendClient(), *args, **kwargs)


# --- which call is which run --------------------------------------------------

@pytest.mark.parametrize("name", sorted(logic.RUNS) + list(logic.NOT_RUNS))
def test_a_call_names_its_run_by_the_client_method(name):
    assert inspect.iscoroutinefunction(getattr(BackendClient, name))
    call = _coroutine(name)
    try:
        assert logic.run_of(call) == name
    finally:
        call.close()


def test_runs_and_not_runs_do_not_overlap():
    assert set(logic.RUNS).isdisjoint(logic.NOT_RUNS)
    assert set(logic.LEAVE_A_REPORT) <= set(logic.RUNS)


# --- the line of a notification ----------------------------------------------

@pytest.mark.parametrize("run, reply, line", [
    ("audit", {"mode": "audit", "quick": True, "ok": True,
               "findings": [{"severity": "low"}, {"severity": "high"}, {"severity": "medium"}]},
     "Quick audit finished: 3 findings, highest severity high"),
    ("audit", {"mode": "audit", "quick": False, "ok": True, "findings": []},
     "Full audit finished: no findings"),
    ("audit", {"mode": "audit", "quick": True, "ok": False, "returncode": 2, "findings": []},
     "Quick audit failed: return code 2"),
    ("audit", {"mode": "audit", "quick": True, "ok": True},
     "Quick audit finished, findings unknown"),
    ("harden", {"mode": "harden", "ok": True, "findings": [{"severity": "info"}]},
     "Apply All Safe Fixes finished: 1 finding, highest severity info"),
    ("harden", {"mode": "harden", "ok": False, "error": "provision-security.sh not found"},
     "Apply All Safe Fixes failed: provision-security.sh not found"),
    ("fix", {"mode": "fix", "fix_id": "firewall.disabled", "ok": True, "fix_applied": True},
     "Applied fix firewall.disabled"),
    ("fix", {"mode": "fix", "fix_id": "x.y", "ok": False, "fix_applied": False, "fix_error": "boom"},
     "Fix x.y was not applied: boom"),
    ("process_check", {"error": "verify-processes.sh not found", "findings": []},
     "Process check failed: verify-processes.sh not found"),
    ("process_check", {"checked": 120, "findings": [{"severity": "medium"}]},
     "Process check finished: 1 finding, highest severity medium"),
    ("aide_check", {"source": "aide", "findings": [{"severity": "high"}, {"severity": "high"}]},
     "AIDE check finished: 2 findings, highest severity high"),
    ("compliance_scan", {"source": "openscap", "findings": []},
     "Compliance scan finished: no findings"),
    ("compliance_scan", {"source": "openscap", "findings": [{"severity": "unheard-of"}]},
     "Compliance scan finished: 1 finding"),
    ("restore_backup", {"ok": True, "returncode": 0, "output": "restored"},
     "Restore finished"),
    ("restore_backup", {"ok": False, "returncode": 2, "output": "refused"},
     "Restore failed: return code 2"),
    ("process_check", None, "Process check failed: no result"),
], ids=lambda v: v if isinstance(v, str) and " " not in v else None)
def test_the_outcome_of_a_run_in_one_line(run, reply, line):
    assert logic.outcome_line(run, reply) == line


def test_a_call_that_raised_says_that_it_failed_and_why():
    refused = DBusError("org.astrapi.LinuxSetup1.Error.InProgress", "a run is in progress")
    assert logic.outcome_line("audit", error=refused) == "Audit failed: a run is in progress"
    assert logic.outcome_line("fix", error=RuntimeError()) == "Fix failed: RuntimeError"


def test_the_line_is_one_line_and_short():
    line = logic.outcome_line("process_check", {"error": "first\nsecond " + "x" * 400})
    assert "\n" not in line
    assert len(line) == logic.LINE_MAX
    assert line.startswith("Process check failed: first second ")
    assert line.endswith("...")


def test_apply_all_fixes_ends_in_one_line():
    assert logic.batch_line([("a", True, ""), ("b", False, ""), ("c", True, "")]) == \
        "Apply All Fixes finished: 2 of 3 applied"
    assert logic.batch_line([("a", False, ""), ("b", False, "")]) == \
        "Apply All Fixes failed: none of 2 applied"


# --- whether the end is shown -------------------------------------------------

@pytest.mark.parametrize("run", sorted(logic.RUNS))
def test_a_run_notifies_unless_notifications_are_off(run):
    assert USER_DEFAULTS["notifications.enabled"] is True
    assert logic.notifies(run, dict(USER_DEFAULTS)) is True
    assert logic.notifies(run, {**USER_DEFAULTS, "notifications.enabled": False}) is False
    # Settings that could not be read, or hold no value: the default, on.
    assert logic.notifies(run, None) is True
    assert logic.notifies(run, {}) is True


def test_a_preview_ends_no_run_and_notifies_nothing():
    assert logic.notifies("preview", dict(USER_DEFAULTS)) is False


# --- which report is opened, and when -----------------------------------------

def test_the_report_is_the_copy_provision_security_writes_in_the_users_home():
    assert logic.user_report_path("/home/alice") == "/home/alice/linux-setup-report/latest.md"
    script = (REPO_ROOT / "scripts" / "provision-security.sh").read_text(encoding="utf-8")
    assert 'SUMMARY_MD="$USER_HOME/' + "/".join(logic.REPORT_IN_HOME) + '"' in script


def test_the_wiki_says_when_the_two_settings_act_and_what_opens():
    text = (REPO_ROOT / "docs" / "wiki" / "GUI-Dashboard-(Qt).md").read_text(encoding="utf-8")
    rows = {line.split("|")[1].strip(): line for line in text.splitlines()
            if line.startswith("| ")}
    assert "~/" + "/".join(logic.REPORT_IN_HOME) in rows["Open report after a run"]
    assert "when that run wrote it" in rows["Open report after a run"]
    assert "outcome in one line" in rows["Enable notifications"]
    page = " ".join(text.split())
    assert "are read when a run has ended" in page
    assert "org.freedesktop.Notifications" in page
    assert "the output log then says that the notification was not shown" in page


def test_the_home_is_the_one_the_passwd_database_gives():
    assert logic.home_of(os.getuid()) == pwd.getpwuid(os.getuid()).pw_dir
    known = {entry.pw_uid for entry in pwd.getpwall()}
    unknown = next(uid for uid in range(60000, 2**31) if uid not in known)
    assert logic.home_of(unknown) is None


def test_without_a_home_nothing_opens_and_the_log_says_why():
    # A finished run is not turned into a failed one by a missing passwd entry.
    assert logic.user_report_path(None) is None
    assert logic.user_report_path("") is None
    assert logic.report_state(None) is None
    assert logic.report_to_open("audit", ON, None, None, time.time()) == (
        False, "Report not opened: the user the GUI runs as has no home in the passwd database.")
    assert logic.report_to_open("audit", dict(USER_DEFAULTS), None, None, time.time()) == (False, None)


def test_the_decision_takes_no_path_from_the_daemons_reply():
    # What is opened is the path the window computes, never the reply's
    # artifacts.report_md (the daemon's own copy) or any other path in it.
    assert list(inspect.signature(logic.report_to_open).parameters) == [
        "run", "user_settings", "path", "state", "started"]


def _report(tmp_path, age=0.0):
    path = tmp_path / "linux-setup-report" / "latest.md"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("# report\n", encoding="utf-8")
    if age:
        when = time.time() - age
        os.utime(path, (when, when))
    return str(path)


ON = {**USER_DEFAULTS, "report.auto_open": True}


@pytest.mark.parametrize("run", logic.LEAVE_A_REPORT)
def test_a_fresh_report_opens_when_the_user_wants_it(tmp_path, run):
    started = time.time() - 5
    path = _report(tmp_path)
    assert logic.report_to_open(run, ON, path, logic.report_state(path), started) == (True, None)


def test_nothing_opens_while_the_setting_is_off(tmp_path):
    assert USER_DEFAULTS["report.auto_open"] is False
    started = time.time() - 5
    path = _report(tmp_path)
    state = logic.report_state(path)
    for settings in (dict(USER_DEFAULTS), None, {}, {"report.auto_open": "yes"}):
        assert logic.report_to_open("audit", settings, path, state, started) == (False, None)


@pytest.mark.parametrize("run", ["process_check", "aide_check", "compliance_scan",
                                 "restore_backup", "preview"])
def test_a_run_that_writes_no_report_opens_none(tmp_path, run):
    path = _report(tmp_path)
    assert logic.report_to_open(run, ON, path, logic.report_state(path), time.time() - 5) == \
        (False, None)


def test_a_missing_report_opens_nothing_and_says_so(tmp_path):
    path = str(tmp_path / "linux-setup-report" / "latest.md")
    assert logic.report_state(path) is None
    assert logic.report_to_open("audit", ON, path, None, time.time()) == (
        False, f"Report not opened: {path} is not there.")


def test_a_report_from_before_the_run_opens_nothing_and_says_so(tmp_path):
    path = _report(tmp_path, age=60)
    started = time.time() - 5
    assert logic.report_to_open("harden", ON, path, logic.report_state(path), started) == (
        False, f"Report not opened: this run did not write {path}.")


def test_only_a_regular_file_opens(tmp_path):
    target = _report(tmp_path / "elsewhere")
    link = tmp_path / "linux-setup-report" / "latest.md"
    link.parent.mkdir(parents=True)
    link.symlink_to(target)
    started = time.time() - 5
    assert logic.report_to_open("fix", ON, str(link), logic.report_state(str(link)), started) == (
        False, f"Report not opened: {link} is not a regular file.")
    folder = tmp_path / "folder"
    folder.mkdir()
    assert logic.report_to_open("fix", ON, str(folder), logic.report_state(str(folder)), started)[0] \
        is False
