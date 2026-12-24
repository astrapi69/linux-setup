"""What the CLI prints on standard output with --json: one JSON document.

Three subcommands take --json: plan, processes and compliance. processes
and compliance run a script (verify-processes.sh, compliance-scan.sh) that
writes lines for a person while it works, and then print the report the
script wrote; with --json the script's standard output goes to the CLI's
standard error, and a report that is not JSON gives a document that says
so. plan runs provision-security.sh plan with its output captured and
prints the plan. Without --json the output stays as it was.

Each case runs the CLI in this process with a stand-in for the script: a
bash script that writes a line for a person to standard output and one to
standard error, as the real scripts do. capfd captures the file
descriptors 1 and 2, so it sees what the stand-in writes as a terminal or
a pipe would.
"""

import json
import subprocess
import sys

import pytest

from backend import linux_setup_cli as cli
from backend import services

FOR_A_PERSON = "== a line the script writes for a person =="
ON_STDERR = "a line the script writes on standard error"
PROCESSES_DOC = {"findings": [{"id": "proc.tmp_exec", "severity": "high", "title": "x"}]}
COMPLIANCE_DOC = {"findings": [], "profile": "cis"}
PLAN_DOC = {"profile": "desktop", "actions": []}


def _run(monkeypatch, argv):
    monkeypatch.setattr(sys, "argv", ["linux-setup"] + argv)
    code = 0
    try:
        cli.main()
    except SystemExit as exc:
        code = exc.code or 0
    return code


def _stand_in(path, rc=0, extra=""):
    path.write_text(
        "#!/usr/bin/env bash\n"
        f'echo "{FOR_A_PERSON}"\n'
        f'echo "{ON_STDERR}" >&2\n'
        f"{extra}"
        f"exit {rc}\n",
        encoding="utf-8",
    )


@pytest.fixture
def scripts(tmp_path, monkeypatch):
    """A scripts directory with stand-ins, and the two report paths."""
    d = tmp_path / "scripts"
    d.mkdir()
    _stand_in(d / "verify-processes.sh")
    _stand_in(d / "compliance-scan.sh")
    monkeypatch.setattr(cli, "SCRIPTS_DIR", d)
    processes = tmp_path / "processes.json"
    processes.write_text(json.dumps(PROCESSES_DOC), encoding="utf-8")
    compliance = tmp_path / "compliance.json"
    compliance.write_text(json.dumps(COMPLIANCE_DOC), encoding="utf-8")
    monkeypatch.setattr(cli, "PROCESSES_REPORT", str(processes))
    monkeypatch.setattr(cli, "COMPLIANCE_REPORT", str(compliance))
    return {"dir": d, "processes": processes, "compliance": compliance}


# The script's line goes to standard error; standard output is the report.
def test_processes_json_prints_only_the_report(monkeypatch, scripts, capfd):
    code = _run(monkeypatch, ["processes", "--json"])
    out, err = capfd.readouterr()
    assert code == 0
    assert json.loads(out) == PROCESSES_DOC
    assert FOR_A_PERSON in err
    assert ON_STDERR in err


def test_compliance_json_prints_only_the_report(monkeypatch, scripts, capfd):
    code = _run(monkeypatch, ["compliance", "--json"])
    out, err = capfd.readouterr()
    assert code == 0
    assert json.loads(out) == COMPLIANCE_DOC
    assert FOR_A_PERSON in err
    assert ON_STDERR in err


# A report that is not JSON gives a document that names it, on standard
# output, and the exit code of the script.
@pytest.mark.parametrize("cmd", ["processes", "compliance"])
def test_json_with_a_report_that_is_not_json_prints_a_document_that_says_so(monkeypatch, scripts, capfd, cmd):
    scripts[cmd].write_text("not a JSON document\n", encoding="utf-8")
    code = _run(monkeypatch, [cmd, "--json"])
    out, _ = capfd.readouterr()
    assert code == 0
    doc = json.loads(out)
    assert doc["findings"] == []
    assert str(scripts[cmd]) in doc["error"]
    assert "not JSON" in doc["error"]


@pytest.mark.parametrize("cmd", ["processes", "compliance"])
def test_json_without_a_report_prints_a_document_that_says_so(monkeypatch, scripts, capfd, cmd):
    scripts[cmd].unlink()
    _run(monkeypatch, [cmd, "--json"])
    out, _ = capfd.readouterr()
    assert json.loads(out) == {"findings": [], "info": "no report yet"}


@pytest.mark.parametrize("cmd", ["processes", "compliance"])
def test_the_exit_code_of_the_script_is_the_exit_code_of_the_cli(monkeypatch, scripts, capfd, cmd):
    name = "verify-processes.sh" if cmd == "processes" else "compliance-scan.sh"
    _stand_in(scripts["dir"] / name, rc=3)
    assert _run(monkeypatch, [cmd, "--json"]) == 3
    out, _ = capfd.readouterr()
    assert json.loads(out)["findings"] is not None
    assert _run(monkeypatch, [cmd]) == 3
    capfd.readouterr()


@pytest.mark.parametrize("cmd", ["processes", "compliance"])
def test_without_json_the_script_line_and_the_summary_go_to_standard_output(monkeypatch, scripts, capfd, cmd):
    code = _run(monkeypatch, [cmd])
    out, err = capfd.readouterr()
    assert code == 0
    lines = out.splitlines()
    assert lines[0] == FOR_A_PERSON
    assert lines[1] == f"Findings: {len(json.loads(scripts[cmd].read_text())['findings'])}"
    assert ON_STDERR in err


def test_plan_json_prints_one_json_document(monkeypatch, tmp_path, capfd):
    """plan runs its script with its output captured (services.run_plan), so
    nothing of the script reaches standard output beside the plan."""
    stand_in = tmp_path / "provision-security.sh"
    _stand_in(stand_in, extra=f"printf '%s' '{json.dumps(PLAN_DOC)}' > \"$LS_PLAN_OUT\"\n")
    real_run = subprocess.run

    def run_the_stand_in(cmd, **kwargs):
        assert cmd[1].endswith("provision-security.sh") and cmd[2] == "plan"
        return real_run(["bash", str(stand_in)] + cmd[2:], **kwargs)

    monkeypatch.setattr(services.subprocess, "run", run_the_stand_in)
    code = _run(monkeypatch, ["plan", "--json"])
    out, _ = capfd.readouterr()
    assert code == 0
    assert json.loads(out) == PLAN_DOC
