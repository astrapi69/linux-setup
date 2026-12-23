"""A run through the backend reads the JSON of that run and of no other.

run_provision expects the run JSON of provision-security.sh under a time
stamp to the second, provision-security_<stamp>.json in LOG_BASE, and the
script names its log and JSON after a stamp as well. PIN marks the
assertions that record what the backend does today: it takes the stamp of
its own clock, reads whatever JSON has that stamp, also when another run
wrote it, and takes the newest JSON of the directory when there is none.

provision-security.sh is replaced by a stand-in that records the stamp it
is handed in LS_RUN_STAMP and writes the run JSON a test asks for under
that stamp; without one it takes a stamp of its own clock, which reads five
seconds after the backend's. The backend reads its clock through
datetime.datetime.now(); the tests replace that clock, so they know the
second a run starts in without waiting for one. The real script runs in
tests/bats/run_reads_its_own_json.bats.
"""

import datetime
import json
import types

import pytest

from backend import linux_setup_backend as backend

# The second every run of these tests starts in, on the backend's clock.
NOW = datetime.datetime(2026, 1, 1, 12, 0, 0)
STAMP_BEFORE = "2026-01-01_115959"
STAMP_NOW = "2026-01-01_120000"
STAMP_NEXT = "2026-01-01_120001"

STAND_IN = """#!/usr/bin/env bash
printf '%s' "${LS_RUN_STAMP-unset}" > "$LS_TEST_STAMP_FILE"
stamp="${LS_RUN_STAMP:-2026-01-01_120005}"
echo "the output of the run with the stamp $stamp"
if [ -n "${LS_TEST_RUN_JSON:-}" ]; then
  printf '%s' "$LS_TEST_RUN_JSON" > "$LS_TEST_LOG_DIR/provision-security_$stamp.json"
fi
exit 0
"""


class _Clock(datetime.datetime):
    """datetime.datetime whose now() without a time zone reads NOW."""

    @classmethod
    def now(cls, tz=None):
        return NOW if tz is None else datetime.datetime.now(tz)


def finding(finding_id):
    return {"id": finding_id, "title": "a finding", "severity": "high",
            "status": "unfixed", "source": "lynis"}


def audit_json(finding_id):
    """The run JSON of an audit, in the shape provision-security.sh writes."""
    return {"run_id": "2026-01-01T11:00:00+00:00", "distro": "Ubuntu 24.04",
            "profile": "desktop", "mode": "audit", "findings": [finding(finding_id)],
            "finished": "2026-01-01T11:00:30+00:00"}


def fix_json(applied, message):
    """The run JSON of a fix: json_add stores fix_applied as a string."""
    doc = {"run_id": "2026-01-01T11:00:00+00:00", "distro": "Ubuntu 24.04",
           "profile": "desktop", "mode": "fix",
           "fix_applied": "true" if applied else "false"}
    doc["fix_note" if applied else "fix_error"] = message
    doc["finished"] = "2026-01-01T11:00:01+00:00"
    return doc


def finding_ids(meta):
    return [f["id"] for f in meta["findings"]]


class Runs:
    """LOG_BASE of the backend, and the stand-in that runs against it."""

    def __init__(self, log_dir, stamp_file, monkeypatch):
        self.log_dir = log_dir
        self._stamp_file = stamp_file
        self._monkeypatch = monkeypatch

    def path(self, stamp, suffix):
        return str(self.log_dir / f"provision-security_{stamp}.{suffix}")

    def earlier_run(self, stamp, suffix, content):
        """A file another run left in LOG_BASE; returns its path."""
        path = self.path(stamp, suffix)
        with open(path, "w", encoding="utf-8") as f:
            f.write(content if isinstance(content, str) else json.dumps(content))
        return path

    def read(self, path):
        with open(path, encoding="utf-8") as f:
            return f.read()

    def will_write(self, run_json):
        self._monkeypatch.setenv("LS_TEST_RUN_JSON", json.dumps(run_json))

    def handed_stamp(self):
        return self._stamp_file.read_text(encoding="utf-8")


@pytest.fixture
def runs(tmp_path, monkeypatch):
    log_dir = tmp_path / "log"
    log_dir.mkdir()
    monkeypatch.setattr(backend, "LOG_BASE", str(log_dir))
    monkeypatch.setattr(backend, "REPORT_DIR", str(tmp_path / "reports"))
    monkeypatch.setattr(backend, "STATE_DIR", str(tmp_path / "state"))
    clock = types.SimpleNamespace(**vars(datetime))
    clock.datetime = _Clock
    monkeypatch.setattr(backend, "datetime", clock)

    fake_backend = tmp_path / "backend" / "linux_setup_backend.py"
    fake_backend.parent.mkdir(parents=True)
    fake_backend.write_text("", encoding="utf-8")
    script = tmp_path / "scripts" / "provision-security.sh"
    script.parent.mkdir(parents=True)
    script.write_text(STAND_IN, encoding="utf-8")
    script.chmod(0o755)
    monkeypatch.setattr(backend, "__file__", str(fake_backend))

    stamp_file = tmp_path / "handed-stamp.txt"
    monkeypatch.setenv("LS_TEST_STAMP_FILE", str(stamp_file))
    monkeypatch.setenv("LS_TEST_LOG_DIR", str(log_dir))
    monkeypatch.delenv("LS_TEST_RUN_JSON", raising=False)
    monkeypatch.delenv("LS_RUN_STAMP", raising=False)
    monkeypatch.delenv("SUDO_USER", raising=False)
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    return Runs(log_dir, stamp_file, monkeypatch)


# --- another run's JSON has the stamp of the run's second --------------------

def test_an_audit_reads_its_own_findings_when_another_run_has_its_stamp(runs):
    other = runs.earlier_run(STAMP_NOW, "json", audit_json("other.run"))
    runs.will_write(audit_json("own.run"))
    ok, meta = backend.run_provision("audit")
    assert ok is True
    # PIN: the backend takes the other run's JSON, which has its stamp.
    assert meta["artifacts"]["json"] == other
    assert finding_ids(meta) == ["other.run"]
    assert json.loads(runs.read(other)) == audit_json("other.run")


def test_a_fix_reports_its_own_outcome_when_another_run_has_its_stamp(runs):
    # The case measured in CI: the run before ended in the same second, its
    # fix not applied; this run's script applied its fix.
    other = runs.earlier_run(STAMP_NOW, "json", fix_json(False, "the other run's fix failed"))
    runs.will_write(fix_json(True, "applied by this run"))
    ok, meta = backend.run_provision("fix", profile="lynis.KRNL-5830")
    # PIN: the other run's failure is reported as this run's outcome.
    assert ok is False
    assert meta["fix_applied"] is False
    assert meta["fix_error"] == "the other run's fix failed"
    assert meta["artifacts"]["json"] == other
    assert json.loads(runs.read(other)) == fix_json(False, "the other run's fix failed")


# --- the run wrote no JSON ---------------------------------------------------

def test_an_audit_that_wrote_no_json_has_no_findings(runs):
    other = runs.earlier_run(STAMP_BEFORE, "json", audit_json("other.run"))
    ok, meta = backend.run_provision("audit")
    assert ok is True
    # PIN: the newest JSON of the directory stands in for the missing one.
    assert meta["artifacts"]["json"] == other
    assert finding_ids(meta) == ["other.run"]


def test_a_fix_that_wrote_no_json_is_not_reported_as_applied(runs):
    other = runs.earlier_run(STAMP_BEFORE, "json", fix_json(True, "applied by the other run"))
    ok, meta = backend.run_provision("fix", profile="lynis.KRNL-5830")
    # PIN: the other run's applied fix is reported as this run's.
    assert ok is True
    assert meta["fix_applied"] is True
    assert meta["artifacts"]["json"] == other


# --- the stamp a run takes ---------------------------------------------------

STAMP_CASES = [
    pytest.param([], STAMP_NOW, id="the second of the clock is free"),
    pytest.param([(STAMP_NOW, "json")], STAMP_NEXT, id="its JSON exists"),
    pytest.param([(STAMP_NOW, "log")], STAMP_NEXT, id="its log exists"),
    pytest.param([(STAMP_NOW, "json"), (STAMP_NEXT, "log"), ("2026-01-01_120002", "json")],
                 "2026-01-01_120003", id="three seconds in a row are taken"),
]


@pytest.mark.parametrize("taken, stamp", STAMP_CASES)
def test_the_stamp_is_the_first_second_whose_log_and_json_are_free(runs, taken, stamp):
    for taken_stamp, suffix in taken:
        runs.earlier_run(taken_stamp, suffix, "another run's file\n")
    _, meta = backend.run_provision("audit")
    # PIN: the stamp is the second of the clock, taken or not.
    assert meta["artifacts"]["log"] == runs.path(STAMP_NOW, "log")


def test_the_log_of_another_run_keeps_its_content(runs):
    other = runs.earlier_run(STAMP_NOW, "log", "the log of another run\n")
    backend.run_provision("audit")
    # PIN: the backend opens the other run's log for writing and empties it.
    assert runs.read(other) != "the log of another run\n"


HANDED_CASES = [
    pytest.param({}, None, id="no stamp set anywhere"),
    pytest.param({"LS_RUN_STAMP": "1999-01-01_000000"}, None, id="one in the caller's environment"),
    pytest.param({}, {"LS_RUN_STAMP": "1998-01-01_000000"}, id="one in extra_env"),
]


@pytest.mark.parametrize("environ, extra_env", HANDED_CASES)
def test_the_script_is_handed_the_stamp_of_the_run(runs, monkeypatch, environ, extra_env):
    for key, value in environ.items():
        monkeypatch.setenv(key, value)
    backend.run_provision("audit", extra_env=extra_env)
    # PIN: the backend hands the script no stamp; it sees what the
    # environment had.
    expected = {**environ, **(extra_env or {})}.get("LS_RUN_STAMP", "unset")
    assert runs.handed_stamp() == expected
