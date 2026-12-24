"""When the window refreshes the last run: gui/refresh_logic.py (issue #88).

The window's wiring is bound in test_refresh_wiring.py; this file binds the
decisions: the interval, when a refresh starts, what its answer shows, and
what the output log says about a refresh that was refused or failed.
"""

import ast
from pathlib import Path

import pytest
from dbus_next.errors import DBusError

from backend.core.settings_schema import USER_DEFAULTS, USER_SCHEMA
from gui import refresh_logic as logic
from gui import run_end_logic

REPO_ROOT = Path(__file__).resolve().parents[2]

AUDIT = {"ts": "2026-12-24T15:00:00+00:00", "mode": "audit", "ok": True,
         "findings": [{"id": "a", "severity": "low"}]}
HARDEN = {"ts": "2026-12-24T15:10:00+00:00", "mode": "harden", "ok": True, "findings": []}
REFUSED = DBusError("org.freedesktop.DBus.Error.AccessDenied",
                    "not authorized for org.astrapi.linux-setup.read")


def _reply(state, at="2026-12-24T15:20:00+00:00"):
    return {"ts": at, "state": state}


def _shown(state=AUDIT):
    """A refresher whose window shows the last run state."""
    refresher = logic.Refresher()
    refresher.loaded(_reply(state))
    return refresher


def _refresh(refresher, reply=None, error=None, waiting=False):
    token = refresher.tick(False)
    assert token is not None
    return refresher.answered(token, reply, error, waiting)


# --- the interval ----------------------------------------------------------------

def test_the_interval_is_the_setting_in_seconds():
    assert USER_DEFAULTS[logic.SETTING] == 60
    assert logic.interval_sec(dict(USER_DEFAULTS)) == 60
    assert logic.interval_sec({**USER_DEFAULTS, logic.SETTING: 5}) == 5
    assert logic.interval_sec({**USER_DEFAULTS, logic.SETTING: 3600}) == 3600
    assert logic.interval_ms({**USER_DEFAULTS, logic.SETTING: 30}) == 30_000


@pytest.mark.parametrize("settings", [
    None, {}, {logic.SETTING: 4}, {logic.SETTING: 3601}, {logic.SETTING: 0},
    {logic.SETTING: -60}, {logic.SETTING: True}, {logic.SETTING: 60.0},
    {logic.SETTING: "60"},
], ids=repr)
def test_an_interval_the_schema_does_not_allow_is_the_default(settings):
    assert logic.interval_sec(settings) == USER_DEFAULTS[logic.SETTING]


def test_the_range_is_the_schemas():
    assert (USER_SCHEMA[logic.SETTING]["min"], USER_SCHEMA[logic.SETTING]["max"]) == (5, 3600)


# --- when a refresh starts -------------------------------------------------------

def test_a_tick_starts_a_refresh_when_nothing_goes_on():
    assert logic.Refresher().tick(False) == 0


def test_no_refresh_while_a_run_goes_on():
    refresher = logic.Refresher()
    refresher.set_busy(True)
    assert refresher.tick(False) is None
    refresher.set_busy(False)
    assert refresher.tick(False) is not None


def test_no_refresh_while_a_dialog_waits_for_the_user():
    assert logic.Refresher().tick(True) is None


def test_no_refresh_overlaps_the_one_before():
    refresher = logic.Refresher()
    token = refresher.tick(False)
    assert refresher.tick(False) is None
    refresher.answered(token, _reply(AUDIT))
    assert refresher.tick(False) is not None


def test_a_failed_refresh_does_not_block_the_next():
    refresher = logic.Refresher()
    refresher.answered(refresher.tick(False), error=REFUSED)
    assert refresher.tick(False) is not None


# --- what an answer shows --------------------------------------------------------

def test_a_last_run_the_window_does_not_show_yet_is_shown():
    assert _refresh(_shown(AUDIT), _reply(HARDEN)) == (True, None)
    # Nothing shown yet, for example after a refused load when the window opened.
    assert _refresh(logic.Refresher(), _reply(AUDIT)) == (True, None)
    assert _refresh(logic.Refresher(), _reply(None)) == (True, None)


def test_the_same_last_run_is_not_shown_again():
    # The reply's own ts is the time of the answer; it does not count.
    refresher = _shown(AUDIT)
    assert _refresh(refresher, _reply(AUDIT, at="2026-12-24T16:00:00+00:00")) == (False, None)
    assert _refresh(refresher, _reply(dict(reversed(list(AUDIT.items()))))) == (False, None)


def test_the_window_reports_what_it_shows():
    refresher = _shown(AUDIT)
    assert _refresh(refresher, _reply(HARDEN)) == (True, None)
    refresher.loaded(_reply(HARDEN))
    assert _refresh(refresher, _reply(HARDEN)) == (False, None)


@pytest.mark.parametrize("run", logic.STORE_THE_LAST_RUN)
def test_the_windows_own_run_is_not_shown_over_its_result(run):
    # The window shows the result of its run; the last run that run stored
    # is taken as shown.
    refresher = _shown(AUDIT)
    refresher.set_busy(True)
    refresher.set_busy(False)
    refresher.run_ended(run)
    assert _refresh(refresher, _reply(HARDEN)) == (False, None)
    assert _refresh(refresher, _reply(HARDEN)) == (False, None)
    # A later run, from outside the window, is shown.
    later = {**HARDEN, "ts": "2026-12-24T16:30:00+00:00"}
    assert _refresh(refresher, _reply(later)) == (True, None)


@pytest.mark.parametrize("run", ["process_check", "aide_check", "compliance_scan",
                                 "restore_backup", "preview"])
def test_a_run_that_stores_no_last_run_lets_the_next_change_show(run):
    refresher = _shown(AUDIT)
    refresher.run_ended(run)
    assert _refresh(refresher, _reply(HARDEN)) == (True, None)


def test_a_load_ends_the_taking_over():
    refresher = _shown(AUDIT)
    refresher.run_ended("fix")
    refresher.loaded(_reply(HARDEN))
    later = {**HARDEN, "ts": "2026-12-24T16:30:00+00:00"}
    assert _refresh(refresher, _reply(later)) == (True, None)


def test_an_answer_that_a_run_overtook_shows_nothing():
    refresher = _shown(AUDIT)
    token = refresher.tick(False)
    refresher.set_busy(True)
    assert refresher.answered(token, _reply(HARDEN)) == (False, None)
    refresher.set_busy(False)
    # The run has ended before the answer came: still a run the refresh did
    # not see.
    token = refresher.tick(False)
    refresher.set_busy(True)
    refresher.set_busy(False)
    assert refresher.answered(token, _reply(HARDEN)) == (False, None)
    # The next tick asks again and shows it.
    assert _refresh(refresher, _reply(HARDEN)) == (True, None)


def test_an_answer_while_a_dialog_waits_shows_nothing_and_the_next_one_does():
    refresher = _shown(AUDIT)
    assert _refresh(refresher, _reply(HARDEN), waiting=True) == (False, None)
    assert _refresh(refresher, _reply(HARDEN)) == (True, None)


# --- a refresh that was refused or failed ---------------------------------------

def test_a_refused_refresh_changes_nothing_and_says_so_once_until_one_succeeds():
    refresher = _shown(AUDIT)
    show, line = _refresh(refresher, error=REFUSED)
    assert show is False
    assert line == ("Automatic refresh refused: not authorized for org.astrapi.linux-setup.read. "
                    "A refresh never asks for a password; it is served again once a click has "
                    "been authorized.")
    assert _refresh(refresher, error=REFUSED) == (False, None)
    assert _refresh(refresher, error=RuntimeError("bus gone")) == (False, None)
    assert _refresh(refresher, {"ts": "x", "error": "Failed to read state: bad"}) == (False, None)
    # A success ends the silence; the next refusal is said again.
    assert _refresh(refresher, _reply(AUDIT)) == (False, None)
    assert _refresh(refresher, error=REFUSED)[1].startswith("Automatic refresh refused: ")


@pytest.mark.parametrize("reply, error, line", [
    (None, DBusError("org.freedesktop.DBus.Error.ServiceUnknown", "no daemon"),
     "Automatic refresh failed: org.freedesktop.DBus.Error.ServiceUnknown: no daemon"),
    (None, RuntimeError(), "Automatic refresh failed: RuntimeError"),
    (None, None, "Automatic refresh failed: no result"),
    ({"ts": "x", "state": None, "error": "Failed to read state: bad"}, None,
     "Automatic refresh failed: Failed to read state: bad"),
], ids=["service", "exception", "no-result", "error-reply"])
def test_a_failed_refresh_says_why(reply, error, line):
    assert _refresh(_shown(AUDIT), reply, error) == (False, line)


def test_the_refusal_is_the_one_the_daemon_raises():
    auth = (REPO_ROOT / "backend" / "auth.py").read_text(encoding="utf-8")
    assert f'ACCESS_DENIED = "{logic.ACCESS_DENIED}"' in auth


# --- which runs store the last run ----------------------------------------------

def test_only_run_provision_stores_the_last_run():
    source = (REPO_ROOT / "backend" / "services.py").read_text(encoding="utf-8")
    tree = ast.parse(source)
    storing = {f.name for f in ast.walk(tree) if isinstance(f, ast.FunctionDef)
               and any(isinstance(c, ast.Call) and ast.unparse(c.func) == "state.save_latest"
                       for c in ast.walk(f))}
    assert storing == {"run_provision"}
    # run_provision runs provision-security.sh, which also writes the report:
    # the same three runs (gui/run_end_logic.py).
    assert set(logic.STORE_THE_LAST_RUN) == set(run_end_logic.LEAVE_A_REPORT)


# --- the wiki ---------------------------------------------------------------------

def test_the_wiki_says_what_the_interval_does_and_when_it_counts():
    text = (REPO_ROOT / "docs" / "wiki" / "GUI-Dashboard-(Qt).md").read_text(encoding="utf-8")
    rows = {line.split("|")[1].strip(): line for line in text.splitlines()
            if line.startswith("| ")}
    row = rows["Refresh interval (s)"]
    assert "5–3600 | 60 |" in row
    assert "without a password prompt" in row
    page = " ".join(text.split())
    assert "is read each time a refresh is due and when the Settings dialog closes" in page
    assert "one line in the output log, and no other until a refresh succeeds" in page
    assert "while a run goes on" in page
