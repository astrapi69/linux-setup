"""A run through the backend reads the JSON of that run and of no other.

run_provision chooses the stamp of a run, the first second from its clock
on whose provision-security_<stamp>.log and .json do not exist in
LOG_BASE yet, and hands it to provision-security.sh in LS_RUN_STAMP; the
script names the run's log and JSON after it. The backend then reads that
JSON and no other: another run's JSON under the same stamp is not taken
(that run's stamp is not free), and a run that wrote none has no findings
and reports no fix as applied. Fixed (PIN turned): the backend took the
stamp of its own clock, read whatever JSON had it, also when another run
had written it, and took the newest JSON of the directory without one.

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

from backend import services as backend
from backend.storage import reports as report_store, runs as run_files, state as state_store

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
    monkeypatch.setattr(run_files, "LOG_BASE", str(log_dir))
    monkeypatch.setattr(report_store, "REPORT_DIR", str(tmp_path / "reports"))
    monkeypatch.setattr(state_store, "STATE_DIR", str(tmp_path / "state"))
    clock = types.SimpleNamespace(**vars(datetime))
    clock.datetime = _Clock
    monkeypatch.setattr(run_files, "datetime", clock)

    fake_backend = tmp_path / "backend" / "services.py"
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
    assert meta["artifacts"]["json"] == runs.path(STAMP_NEXT, "json")
    assert finding_ids(meta) == ["own.run"]
    assert json.loads(runs.read(other)) == audit_json("other.run")


def test_a_fix_reports_its_own_outcome_when_another_run_has_its_stamp(runs):
    # The case measured in CI: the run before ended in the same second, its
    # fix not applied; this run's script applied its fix.
    other = runs.earlier_run(STAMP_NOW, "json", fix_json(False, "the other run's fix failed"))
    runs.will_write(fix_json(True, "applied by this run"))
    ok, meta = backend.run_provision("fix", profile="lynis.KRNL-5830")
    assert ok is True
    assert meta["fix_applied"] is True
    assert meta["fix_note"] == "applied by this run"
    assert "fix_error" not in meta
    assert meta["artifacts"]["json"] == runs.path(STAMP_NEXT, "json")
    assert json.loads(runs.read(other)) == fix_json(False, "the other run's fix failed")


# --- the run wrote no JSON ---------------------------------------------------

def test_an_audit_that_wrote_no_json_has_no_findings(runs):
    other = runs.earlier_run(STAMP_BEFORE, "json", audit_json("other.run"))
    ok, meta = backend.run_provision("audit")
    assert ok is True
    assert meta["artifacts"]["json"] is None
    assert meta["findings"] == []
    assert json.loads(runs.read(other)) == audit_json("other.run")


def test_a_fix_that_wrote_no_json_is_not_reported_as_applied(runs):
    other = runs.earlier_run(STAMP_BEFORE, "json", fix_json(True, "applied by the other run"))
    ok, meta = backend.run_provision("fix", profile="lynis.KRNL-5830")
    assert ok is False
    assert meta["fix_applied"] is False
    assert meta["fix_error"] == backend.FIX_NOT_REPORTED
    assert meta["artifacts"]["json"] is None
    assert meta["findings"] == []
    assert json.loads(runs.read(other)) == fix_json(True, "applied by the other run")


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
    assert meta["artifacts"]["log"] == runs.path(stamp, "log")
    assert runs.handed_stamp() == stamp
    for taken_stamp, suffix in taken:
        assert runs.read(runs.path(taken_stamp, suffix)) == "another run's file\n"


def test_the_log_of_another_run_keeps_its_content(runs):
    other = runs.earlier_run(STAMP_NOW, "log", "the log of another run\n")
    _, meta = backend.run_provision("audit")
    assert runs.read(other) == "the log of another run\n"
    own = f"the output of the run with the stamp {STAMP_NEXT}\n"
    assert runs.read(runs.path(STAMP_NEXT, "log")) == own
    assert meta["output"] == own


HANDED_CASES = [
    pytest.param({}, None, id="no stamp set anywhere"),
    pytest.param({"LS_RUN_STAMP": "1999-01-01_000000"}, None, id="one in the caller's environment"),
    pytest.param({}, {"LS_RUN_STAMP": "1998-01-01_000000"}, id="one in extra_env"),
]


@pytest.mark.parametrize("environ, extra_env", HANDED_CASES)
def test_the_script_is_handed_the_stamp_of_the_run(runs, monkeypatch, environ, extra_env):
    for key, value in environ.items():
        monkeypatch.setenv(key, value)
    _, meta = backend.run_provision("audit", extra_env=extra_env)
    assert runs.handed_stamp() == STAMP_NOW
    assert meta["artifacts"]["log"] == runs.path(STAMP_NOW, "log")
