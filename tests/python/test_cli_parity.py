"""Tests for issue #78 part 1: CLI parity subcommands.

The unified CLI must reach the same capabilities as the GUI:
processes (snapshot check), rollback (list/restore), compliance (scan).
"""

import json
import sys
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))

import linux_setup_cli as cli  # noqa: E402


class FakeProc:
    def __init__(self, returncode=0, stdout=""):
        self.returncode = returncode
        self.stdout = stdout
        self.stderr = ""


@pytest.fixture
def captured(monkeypatch):
    calls = []

    def fake_run(cmd, **kwargs):
        calls.append(cmd)
        return FakeProc(returncode=0)

    monkeypatch.setattr(cli.subprocess, "run", fake_run)
    return calls


def _run(monkeypatch, argv):
    monkeypatch.setattr(sys, "argv", ["linux-setup-cli"] + argv)
    code = 0
    try:
        cli.main()
    except SystemExit as exc:
        code = exc.code or 0
    return code


def test_processes_subcommand_runs_verify_processes(monkeypatch, captured):
    code = _run(monkeypatch, ["processes"])
    assert code == 0
    assert any("verify-processes.sh" in str(c) for c in captured)


def test_processes_json_prints_the_report(monkeypatch, captured, tmp_path, capsys):
    report = tmp_path / "proc.json"
    report.write_text(json.dumps({"findings": [{"id": "proc.tmp_exec", "severity": "high", "title": "x"}]}))
    monkeypatch.setattr(cli, "PROCESSES_REPORT", str(report))
    code = _run(monkeypatch, ["processes", "--json"])
    out = capsys.readouterr().out
    assert code == 0
    assert json.loads(out)["findings"][0]["id"] == "proc.tmp_exec"


def test_processes_exit_code_propagates(monkeypatch):
    def fake_run(cmd, **kwargs):
        return FakeProc(returncode=1)

    monkeypatch.setattr(cli.subprocess, "run", fake_run)
    code = _run(monkeypatch, ["processes"])
    assert code == 1


def test_rollback_list_delegates(monkeypatch, captured):
    code = _run(monkeypatch, ["rollback", "list"])
    assert code == 0
    assert any("rollback.sh" in str(c) and "--list" in c for c in captured)


def test_rollback_restore_passes_backup_and_target(monkeypatch, captured):
    code = _run(monkeypatch, ["rollback", "restore", "/var/backups/x", "/etc/x"])
    assert code == 0
    assert any(
        "rollback.sh" in str(c) and "--restore" in c and "/var/backups/x" in c and "/etc/x" in c
        for c in captured
    )


def test_compliance_subcommand_runs_scan(monkeypatch, captured):
    code = _run(monkeypatch, ["compliance", "--profile", "cis"])
    assert code == 0
    assert any("compliance-scan.sh" in str(c) and "--profile" in c and "cis" in c for c in captured)


def test_compliance_json_prints_the_report(monkeypatch, captured, tmp_path, capsys):
    report = tmp_path / "comp.json"
    report.write_text(json.dumps({"findings": []}))
    monkeypatch.setattr(cli, "COMPLIANCE_REPORT", str(report))
    code = _run(monkeypatch, ["compliance", "--json"])
    assert code == 0
    assert json.loads(capsys.readouterr().out) == {"findings": []}
