"""linux-setup aide: the AIDE check from the CLI (roadmap #79, issue #78).

The CLI runs the check the way the daemon runs it for the GUI's AIDE
Check: services.run_aide_check, which has check-aide.sh write its report to
a file of its own (--json-out) and removes that file after reading it. It
needs root, as audit and fix do; without root nothing runs and the exit
code is 2. Otherwise it prints the report as processes prints its report:
with --json one JSON document on standard output, without it a summary;
the exit code is the script's (0 no differences, 1 differences or a check
that gave no result the script recognizes, 3 AIDE is not installed).

The cases as root run the real check-aide.sh with a stand-in for aide
(AIDE_BIN, the script's test seam); root is the answer of a stand-in for
os.geteuid, so nothing here needs root.
"""

import json
import subprocess
import sys
from pathlib import Path

import pytest

from backend import linux_setup_cli as cli
from backend import services

REPO_ROOT = Path(__file__).resolve().parents[2]
CHECK_AIDE = REPO_ROOT / "scripts" / "check-aide.sh"

DIFFERENCES = ("AIDE found differences between database and filesystem!!\n"
               "Added entries: 2\nRemoved entries: 0\nChanged entries: 1\n")
NO_DIFFERENCES = "AIDE found NO differences between database and filesystem. Looks okay!!\n"
NO_BASELINE = "Couldn't open file /var/lib/aide/aide.db for reading\n"


def _run(monkeypatch, argv):
    monkeypatch.setattr(sys, "argv", ["linux-setup"] + argv)
    code = 0
    try:
        cli.main()
    except SystemExit as exc:
        code = exc.code or 0
    return code


@pytest.fixture
def as_root(monkeypatch):
    monkeypatch.setattr(cli.os, "geteuid", lambda: 0)


@pytest.fixture
def calls(monkeypatch):
    """The commands the services run, each run as it is."""
    ran = []
    real_run = subprocess.run

    def run(cmd, **kwargs):
        ran.append(list(cmd))
        return real_run(cmd, **kwargs)

    monkeypatch.setattr(services.subprocess, "run", run)
    return ran


def _aide_says(monkeypatch, tmp_path, text):
    """A stand-in for aide that prints text and exits 1, as aide does after a check."""
    stand_in = tmp_path / "aide-stand-in"
    (tmp_path / "aide.out").write_text(text, encoding="utf-8")
    stand_in.write_text(f"#!/usr/bin/env bash\ncat -- '{tmp_path / 'aide.out'}'\nexit 1\n", encoding="utf-8")
    stand_in.chmod(0o755)
    monkeypatch.setenv("AIDE_BIN", str(stand_in))


def test_the_cli_calls_the_function_the_daemon_calls_for_the_gui():
    assert cli.run_aide_check is services.run_aide_check


@pytest.mark.parametrize("argv", [["aide"], ["aide", "--json"]])
def test_without_root_nothing_runs_and_the_exit_code_is_2(monkeypatch, capsys, calls, argv):
    monkeypatch.setattr(cli.os, "geteuid", lambda: 1000)
    assert _run(monkeypatch, argv) == 2
    out, err = capsys.readouterr()
    assert calls == []
    assert "aide needs root" in err and "Nothing was checked." in err
    if "--json" in argv:
        doc = json.loads(out)
        assert doc["findings"] == [] and "needs root" in doc["error"]
    else:
        assert out == ""


def test_as_root_check_aide_writes_its_report_to_a_file_of_its_own(
        monkeypatch, tmp_path, capsys, calls, as_root):
    _aide_says(monkeypatch, tmp_path, DIFFERENCES)
    assert _run(monkeypatch, ["aide", "--json"]) == 1
    capsys.readouterr()
    assert len(calls) == 1
    cmd = calls[0]
    assert cmd[:3] == ["bash", str(CHECK_AIDE), "--json-out"]
    report = Path(cmd[3])
    # Neither the report of a run as the user nor that of the weekly timer.
    assert report.name.startswith("linux-setup-report-") and report.suffix == ".json"
    assert not report.exists(), "the report file is removed after reading"


def test_json_prints_the_report_as_one_document_with_the_exit_code_of_the_script(
        monkeypatch, tmp_path, capsys, calls, as_root):
    _aide_says(monkeypatch, tmp_path, DIFFERENCES)
    assert _run(monkeypatch, ["aide", "--json"]) == 1
    out, _ = capsys.readouterr()
    doc = json.loads(out)
    assert doc["source"] == "aide" and doc["returncode"] == 1
    assert [(f["id"], f["severity"], f["detail"]) for f in doc["findings"]] == [
        ("aide.changes_detected", "high", "added: 2, removed: 0, changed: 1")]
    assert "output" not in doc


def test_without_json_a_summary_of_the_findings_goes_to_standard_output(
        monkeypatch, tmp_path, capsys, calls, as_root):
    _aide_says(monkeypatch, tmp_path, DIFFERENCES)
    assert _run(monkeypatch, ["aide"]) == 1
    out, _ = capsys.readouterr()
    assert out.splitlines() == ["Findings: 1", "  [HIGH] AIDE found filesystem changes"]


def test_no_differences_exit_code_0(monkeypatch, tmp_path, capsys, calls, as_root):
    _aide_says(monkeypatch, tmp_path, NO_DIFFERENCES)
    assert _run(monkeypatch, ["aide", "--json"]) == 0
    doc = json.loads(capsys.readouterr().out)
    assert doc["findings"] == [] and doc["returncode"] == 0
    assert _run(monkeypatch, ["aide"]) == 0
    assert capsys.readouterr().out.splitlines() == ["Findings: 0"]


def test_a_check_without_a_result_gives_aides_message_and_exit_code_1(
        monkeypatch, tmp_path, capsys, calls, as_root):
    _aide_says(monkeypatch, tmp_path, NO_BASELINE)
    assert _run(monkeypatch, ["aide", "--json"]) == 1
    doc = json.loads(capsys.readouterr().out)
    assert [f["id"] for f in doc["findings"]] == ["aide.check_failed"]
    assert NO_BASELINE.strip() in doc["findings"][0]["detail"]


def test_without_aide_the_script_says_so_and_the_exit_code_is_3(
        monkeypatch, tmp_path, capsys, calls, as_root):
    monkeypatch.setenv("AIDE_BIN", str(tmp_path / "no-such-aide"))
    assert _run(monkeypatch, ["aide", "--json"]) == 3
    out, _ = capsys.readouterr()
    doc = json.loads(out)
    assert doc["findings"] == [] and doc["returncode"] == 3
    assert doc["error"] == "aide not found; install it with scripts/install-aide.sh"
    assert _run(monkeypatch, ["aide"]) == 3
    out, err = capsys.readouterr()
    assert out == ""
    assert "AIDE check: aide not found; install it with scripts/install-aide.sh" in err


def test_a_run_that_gave_no_exit_code_ends_with_exit_code_1(monkeypatch, capsys, as_root):
    """services.run_aide_check answers without a returncode when the script
    is missing or ran out of time."""
    monkeypatch.setattr(cli, "run_aide_check", lambda: {"error": "check-aide.sh not found", "findings": []})
    assert _run(monkeypatch, ["aide", "--json"]) == 1
    assert json.loads(capsys.readouterr().out)["error"] == "check-aide.sh not found"
