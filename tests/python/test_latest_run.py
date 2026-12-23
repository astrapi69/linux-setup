"""What GetLatest returns for runs that did not go through the backend.

A run started as `sudo bash scripts/provision-security.sh harden`, by
`make harden` or from the TUI writes only its run JSON to LOG_BASE; the
stored state (STATE_DIR/latest.json) is written by run_provision alone.
get_latest must show the newest finished audit or harden run, whoever
started it. The script writes `finished` as the last JSON write of a run,
so a file without it is a run still going or one that died.

The fixtures have the shape provision-security.sh writes (json_set and
json_append: top-level string keys, `findings` an array of objects, absent
when no finding was appended).
"""

import json
import os
import sys
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))
sys.path.insert(0, str(REPO_ROOT))

import linux_setup_backend as backend  # noqa: E402
from gui import findings_logic  # noqa: E402

STORED_TS = "2026-01-01T10:00:00+00:00"
FINDING = {"id": "firewall.disabled", "title": "UFW firewall is not active",
           "severity": "high", "status": "unfixed", "source": "ufw"}
OTHER_FINDING = {"id": "ssh.password_auth_enabled", "title": "SSH password login",
                 "severity": "medium", "status": "unfixed", "source": "ssh"}


@pytest.fixture
def dirs(tmp_path, monkeypatch):
    monkeypatch.setattr(backend, "LOG_BASE", str(tmp_path / "log"))
    monkeypatch.setattr(backend, "REPORT_DIR", str(tmp_path / "reports"))
    monkeypatch.setattr(backend, "STATE_DIR", str(tmp_path / "state"))
    (tmp_path / "log").mkdir()
    (tmp_path / "state").mkdir()
    return tmp_path


def write_stored(dirs, **extra):
    state = {"mode": "audit", "profile": "desktop", "ts": STORED_TS, "ok": True,
             "returncode": 0, "findings": [OTHER_FINDING],
             "artifacts": {"log": None, "json": None, "report_md": None}}
    state.update(extra)
    path = dirs / "state" / "latest.json"
    path.write_text(json.dumps(state), encoding="utf-8")
    return path


def write_run(dirs, stamp, mode="harden", finished="", findings=None, **extra):
    """A run JSON as the script writes it; `finished` is its last key."""
    doc = {"run_id": "2026-01-01T00:00:00+00:00", "distro": "Ubuntu 24.04",
           "profile": "desktop", "mode": mode}
    if findings is not None:
        doc["findings"] = findings
    doc.update(extra)
    if finished:
        doc["finished"] = finished
    path = dirs / "log" / f"provision-security_{stamp}.json"
    path.write_text(json.dumps(doc), encoding="utf-8")
    return path


# A terminal run that ended after the stored one (11:00:05 UTC) and one that
# ended before it (08:00:05 UTC); the names carry the local time of the run.
NEWER = ("2026-01-01_120000", "2026-01-01T12:00:05+01:00")
OLDER = ("2026-01-01_090000", "2026-01-01T09:00:05+01:00")


def test_no_state_and_no_run_json(dirs):
    result = backend.get_latest()
    assert result["state"] is None
    assert result["info"] == "No runs yet."
    assert "error" not in result


def test_only_a_stored_state(dirs):
    write_stored(dirs)
    result = backend.get_latest()
    assert result["state"]["findings"] == [OTHER_FINDING]
    assert "origin" not in result["state"]


@pytest.mark.parametrize("mode", ["audit", "harden"])
def test_a_finished_terminal_run_newer_than_the_stored_state(dirs, mode):
    write_stored(dirs)
    path = write_run(dirs, NEWER[0], mode=mode, finished=NEWER[1], findings=[FINDING])
    state = backend.get_latest()["state"]
    assert state["findings"] == [FINDING]
    assert state["mode"] == mode
    assert state["profile"] == "desktop"
    assert state["ts"] == NEWER[1]
    assert state["artifacts"]["json"] == str(path)
    assert state["origin"] == "run-json"
    assert "_finished" not in state


def test_a_finished_terminal_run_without_findings_is_an_empty_list(dirs):
    # The script appends a finding only when there is one: no key, no finding.
    write_stored(dirs)
    write_run(dirs, NEWER[0], mode="audit", finished=NEWER[1])
    state = backend.get_latest()["state"]
    assert state["findings"] == []
    assert state["origin"] == "run-json"


def test_a_finished_terminal_run_when_nothing_is_stored(dirs):
    write_run(dirs, NEWER[0], finished=NEWER[1], findings=[FINDING])
    result = backend.get_latest()
    assert result["state"]["findings"] == [FINDING]
    assert result["state"]["origin"] == "run-json"
    assert "info" not in result
    assert "error" not in result


def test_a_derived_state_reads_as_a_completed_run(dirs):
    write_run(dirs, NEWER[0], mode="harden", finished=NEWER[1], findings=[FINDING])
    state = backend.get_latest()["state"]
    text, good = findings_logic.last_run_status(state)
    assert good is True
    assert text == f"Last run: {NEWER[1]} | harden | 1 findings"
    write_run(dirs, "2026-01-01_130000", mode="audit", finished="2026-01-01T13:00:05+01:00")
    state = backend.get_latest()["state"]
    assert findings_logic.empty_view_message(state) == findings_logic.ALL_CLEAR


def test_an_older_finished_run_does_not_win(dirs):
    write_stored(dirs)
    write_run(dirs, OLDER[0], finished=OLDER[1], findings=[FINDING])
    state = backend.get_latest()["state"]
    assert state["findings"] == [OTHER_FINDING]
    assert "origin" not in state


def test_an_unfinished_newer_run_is_skipped_for_the_older_finished_one(dirs):
    write_stored(dirs, ts="2026-01-01T08:00:00+00:00")
    write_run(dirs, "2026-01-01_120000", findings=[OTHER_FINDING])  # no `finished`
    write_run(dirs, "2026-01-01_100000", finished="2026-01-01T10:00:05+01:00",
              findings=[FINDING])
    state = backend.get_latest()["state"]
    assert state["findings"] == [FINDING]
    assert state["origin"] == "run-json"
    assert state["ts"] == "2026-01-01T10:00:05+01:00"


def test_an_unfinished_run_alone_changes_nothing(dirs):
    write_stored(dirs)
    write_run(dirs, NEWER[0], findings=[FINDING])
    state = backend.get_latest()["state"]
    assert state["findings"] == [OTHER_FINDING]
    assert "origin" not in state


def test_a_newer_fix_run_is_never_the_latest_run(dirs):
    write_stored(dirs, ts="2026-01-01T08:00:00+00:00")
    write_run(dirs, "2026-01-01_120000", mode="fix", finished="2026-01-01T12:00:05+01:00",
              fix_applied="true")
    write_run(dirs, "2026-01-01_100000", finished="2026-01-01T10:00:05+01:00",
              findings=[FINDING])
    state = backend.get_latest()["state"]
    assert state["findings"] == [FINDING]
    assert state["mode"] == "harden"
    assert state["origin"] == "run-json"


def test_a_fix_run_alone_changes_nothing(dirs):
    write_stored(dirs)
    write_run(dirs, NEWER[0], mode="fix", finished=NEWER[1], fix_applied="true")
    state = backend.get_latest()["state"]
    assert state["findings"] == [OTHER_FINDING]
    assert "origin" not in state


def test_a_broken_run_file_is_skipped_and_never_raises(dirs):
    write_stored(dirs, ts="2026-01-01T08:00:00+00:00")
    (dirs / "log" / "provision-security_2026-01-01_130000.json").write_text(
        '{"mode": "harden", "finished": "2026-01-01T13:0', encoding="utf-8")
    (dirs / "log" / "provision-security_2026-01-01_125900.json").write_text(
        "[1, 2]", encoding="utf-8")
    (dirs / "log" / "provision-security_2026-01-01_125800.json").write_bytes(b"\xff\xfe\x00")
    write_run(dirs, "2026-01-01_100000", finished="2026-01-01T10:00:05+01:00",
              findings=[FINDING])
    result = backend.get_latest()
    assert "error" not in result
    assert result["state"]["findings"] == [FINDING]
    assert result["state"]["origin"] == "run-json"


def test_only_broken_run_files_leave_the_stored_state(dirs):
    write_stored(dirs)
    (dirs / "log" / "provision-security_2026-01-01_130000.json").write_text(
        "{", encoding="utf-8")
    result = backend.get_latest()
    assert "error" not in result
    assert result["state"]["findings"] == [OTHER_FINDING]


def test_the_name_decides_not_the_mtime(dirs):
    write_stored(dirs, ts="2026-01-01T08:00:00+00:00")
    newer_name = write_run(dirs, "2026-01-01_120000", finished="2026-01-01T12:00:05+01:00",
                           findings=[FINDING])
    older_name = write_run(dirs, "2026-01-01_100000", finished="2026-01-01T10:00:05+01:00",
                           findings=[OTHER_FINDING])
    os.utime(newer_name, (1_000, 1_000))
    os.utime(older_name, (2_000_000_000, 2_000_000_000))
    state = backend.get_latest()["state"]
    assert state["findings"] == [FINDING]
    assert state["origin"] == "run-json"
    assert state["artifacts"]["json"] == str(newer_name)


def test_only_the_newest_files_are_looked_at(dirs):
    write_stored(dirs)
    # 25 unfinished runs hide the one finished run below the look-back limit.
    write_run(dirs, "2026-01-01_120000", finished=NEWER[1], findings=[FINDING])
    for minute in range(25):
        write_run(dirs, f"2026-01-01_13{minute:02d}00")
    state = backend.get_latest()["state"]
    assert state["findings"] == [OTHER_FINDING]
    assert "origin" not in state


def test_get_latest_does_not_write_the_stored_state(dirs):
    write_run(dirs, NEWER[0], finished=NEWER[1], findings=[FINDING])
    backend.get_latest()
    assert not (dirs / "state" / "latest.json").exists()
    stored = write_stored(dirs)
    before = stored.read_text(encoding="utf-8")
    backend.get_latest()
    assert stored.read_text(encoding="utf-8") == before


def test_the_stored_state_is_unreadable_and_a_finished_run_exists(dirs):
    (dirs / "state" / "latest.json").write_text("{", encoding="utf-8")
    write_run(dirs, NEWER[0], finished=NEWER[1], findings=[FINDING])
    result = backend.get_latest()
    assert result["state"]["findings"] == [FINDING]
    assert result["state"]["origin"] == "run-json"
    assert "error" not in result
