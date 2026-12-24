"""Every producer's findings fit the model (issue #146).

Each test takes a producer's real output where it can: the findings
provision-security.sh writes as literals, the jq programs it builds Lynis',
the AIDE renewal's and its other findings with, and the python writers of
the check scripts, run as the scripts have them (script_producers.py), on
the AppArmor and USBGuard lines verify-security-json.sh hands to its writer
among other inputs. The model is backend/core/findings.py, the check
backend/validation/documents.py.
"""

import json
import re
import shutil
import subprocess
import sys

import pytest

from backend import services as backend
from backend.core.findings import SEVERITIES, STATUSES
from backend.validation.documents import (
    finding_problems, findings_problems, report_problems,
)
from backend.validation.problem import Problem
from script_producers import SCRIPTS, run_writer, script_text

PROVISION = script_text("provision-security.sh")


def _jq_program(pattern):
    match = re.search(pattern, PROVISION, re.S)
    assert match, f"no jq program matching {pattern!r} in provision-security.sh"
    return match.group(1)


def _jq(*args):
    assert shutil.which("jq"), "jq is needed to run the script's jq programs"
    proc = subprocess.run(["jq", *args], capture_output=True, text=True, check=True, timeout=30)
    return [json.loads(line) for line in proc.stdout.splitlines() if line.strip()]


# --- provision-security.sh ---------------------------------------------------

def test_the_findings_provision_security_writes_as_literals():
    literals = re.findall(r"""json_append "findings" '(\{.*?\})'""", PROVISION)
    assert len(literals) >= 5
    for literal in literals:
        finding = json.loads(literal)
        assert finding_problems(finding) == [], literal


def test_the_lynis_findings_of_provision_security(tmp_path):
    program = _jq_program(r"lynis_findings\(\) \{\n  jq -R -c '(.*?)' \"\$1\"\n\}")
    report = tmp_path / "lynis-report.dat"
    report.write_text(
        "warning[]=SSH-7408|Disable password authentication|sshd_config|Set it to no|\n"
        "suggestion[]=KRNL-5830|Reboot the system|-|-|\n"
        "suggestion[]=|||\n"
        "hardening_index=63\n",
        encoding="utf-8",
    )
    findings = _jq("-R", "-c", program, str(report))
    assert [f["id"] for f in findings] == ["lynis.SSH-7408", "lynis.KRNL-5830", "lynis."]
    assert findings_problems(findings) == []


def test_the_lynis_summary_finding_of_provision_security():
    program = _jq_program(r"--arg report \"\$LYNIS_REPORT\" \\\n\s*'(.*?)'\)\"")
    (finding,) = _jq("-n", "-c", "--arg", "count", "4", "--arg", "report",
                     "/var/log/lynis-report.dat", program)
    assert finding["id"] == "lynis.suggestions_not_listed"
    assert finding_problems(finding) == []


_SSH_BASELINE_FINDING = (
    r"ssh_baseline_not_applied_finding\(\) \{\n"
    r"  local detail=\"\$\{2:-([^\"$`\\}]*)\}\"\n"
    r"  jq -n -c --arg title \"\$1\" --arg detail \"\$detail\" '(.*?)'\n\}")


@pytest.mark.parametrize("title, detail_of", [
    ("SSH baseline not applied, SSH left as it was: key login over SSH as alice "
     "is not confirmed (no: alice has no usable public key in "
     "/home/alice/.ssh/authorized_keys, /home/alice/.ssh/authorized_keys2).", "default"),
    ("SSH baseline not applied, SSH left as it was: sshd -t refuses the configuration "
     "with the drop-in, so harden removed the drop-in again and did not reload sshd.",
     "refused"),
], ids=["key-login-not-confirmed", "sshd-t-refuses"])
def test_the_ssh_baseline_finding_of_provision_security(title, detail_of):
    """harden left SSH as it was: key login over SSH is not confirmed, or
    sshd -t refused the configuration before or with the drop-in."""
    match = re.search(_SSH_BASELINE_FINDING, PROVISION, re.S)
    assert match, "no ssh_baseline_not_applied_finding in provision-security.sh"
    default, program = match.groups()
    refused = re.findall(r'^SSH_BASELINE_REFUSED_DETAIL="([^"$`\\]*)"$', PROVISION, re.M)
    assert len(refused) == 1
    detail = default if detail_of == "default" else refused[0]
    (finding,) = _jq("-n", "-c", "--arg", "title", title, "--arg", "detail", detail, program)
    assert (finding["id"], finding["title"], finding["severity"], finding["status"],
            finding["source"], finding["detail"]) == (
        "ssh.baseline_not_applied", title, "high", "unfixed", "ssh", detail)
    assert "did not reload sshd" in finding["detail"]
    assert finding_problems(finding) == []


def test_the_aide_renewal_finding_of_provision_security(tmp_path):
    program = _jq_program(r"jq -c --arg report \"\$report\" '(.*?)' \"\$report\"")
    report = tmp_path / "aide_pre_renew_report.json"
    report.write_text(json.dumps({"source": "aide", "findings": [
        {"id": "aide.changes_detected", "title": "AIDE found filesystem changes",
         "severity": "high", "status": "unfixed", "source": "aide",
         "detail": "added: 1, removed: 0, changed: 2"}]}), encoding="utf-8")
    (finding,) = _jq("-c", "--arg", "report", str(report), program, str(report))
    assert finding["id"] == "aide.baseline_renewed"
    assert finding_problems(finding) == []


# A finding built from values the run knows only then:
# json_append "findings" "$(jq -n -c --arg <name> "<value>"... '<program>')".
_JQ_N_FINDING = re.compile(
    r'json_append "findings" "\$\(jq -n -c ((?:--arg \w+ "[^"]*"\s*(?:\\\n\s*)?)+)\'([^\']*)\'\)"')
JQ_N_FINDINGS = [
    pytest.param(re.findall(r"--arg (\w+)", args), program,
                 id=re.search(r'\bid: "([^"]+)"', program).group(1))
    for args, program in _JQ_N_FINDING.findall(PROVISION)
]


def test_provision_security_builds_these_findings_with_jq():
    ids = {param.id for param in JQ_N_FINDINGS}
    assert {"setup.earlier_units_present", "setup.earlier_tree_present",
            "lynis.suggestions_not_listed", "report.copy_failed"} <= ids


@pytest.mark.parametrize("names, program", JQ_N_FINDINGS)
def test_the_findings_provision_security_builds_with_jq(names, program):
    values = [arg for name in names for arg in ("--arg", name, f"<{name}>")]
    (finding,) = _jq("-n", "-c", *values, program)
    assert finding_problems(finding) == []


def test_every_finding_provision_security_appends_is_run_above():
    """A literal, a jq -n program, "$finding": the AIDE renewal's, each of
    Lynis' and each of the process check's (verify-processes.sh), or the
    SSH baseline's (ssh_baseline_not_applied_finding), whose programs the
    tests above and below run."""
    appends = re.findall(r'json_append "findings" ', PROVISION)
    literals = re.findall(r"""json_append "findings" '(\{.*?\})'""", PROVISION)
    variables = re.findall(r'json_append "findings" "\$finding"\n', PROVISION)
    ssh_baseline = re.findall(r'json_append "findings" "\$\(ssh_baseline_not_applied_finding ', PROVISION)
    assert len(variables) == 3
    # Key login not confirmed; sshd -t refuses the configuration before the
    # drop-in, or with it (the drop-in put back, or the new one removed).
    assert len(ssh_baseline) == 4
    assert len(appends) == len(literals) + len(JQ_N_FINDINGS) + len(variables) + len(ssh_baseline)


# --- the check scripts --------------------------------------------------------

def test_the_report_of_verify_processes(tmp_path):
    rows = [
        ("proc.tmp_exec", "high", "101", "sh", "/tmp/x", "runs from /tmp"),
        ("proc.deleted_exec", "high", "102", "app", "/opt/app (deleted)", ""),
        ("proc.shell_from_daemon", "high", "103", "bash", "/usr/bin/bash", "parent sshd"),
        ("proc.root_unexpected", "medium", "104", "tool", "/home/u/tool", ""),
        ("proc.unowned_exec", "medium", "105", "bin", "/usr/local/bin/bin", ""),
        ("proc.unexpected_listener", "medium", "?", "", "", "0.0.0.0:8080"),
        ("proc.control_characters", "high", "106", "a\tb", "/usr/bin/x\ny", ""),
    ]
    # The script hands its findings over as fields that each end with a NUL
    # byte, six to a finding (add_finding in verify-processes.sh).
    handover = tmp_path / "findings"
    handover.write_bytes(b"".join(field.encode("utf-8") + b"\0" for row in rows for field in row))
    doc = run_writer("verify-processes.sh", tmp_path / "out.json", handover, 42)
    assert len(doc["findings"]) == len(rows)
    assert [f["id"] for f in doc["findings"]] == [row[0] for row in rows]
    assert report_problems(doc) == []
    # A control character in a name or a path is shown, not passed on.
    assert doc["findings"][-1]["comm"] == "a\\tb"
    assert doc["findings"][-1]["exe"] == "/usr/bin/x\\ny"


@pytest.mark.parametrize("output", [
    "AIDE found differences between database and filesystem!!\n"
    "  Added entries:\t1\n  Removed entries:\t0\n  Changed entries:\t2\n",
    "AIDE found NO differences between database and filesystem. Looks okay!!\n",
    "Couldn't open file /var/lib/aide/aide.db for reading\n",
], ids=["changes", "no-changes", "no-result"])
def test_the_report_of_check_aide(tmp_path, output):
    (tmp_path / "aide_output.txt").write_text(output, encoding="utf-8")
    doc = run_writer("check-aide.sh", tmp_path / "out.json", tmp_path)
    assert report_problems(doc) == []


XCCDF = """<?xml version="1.0"?>
<Benchmark xmlns="http://checklists.nist.gov/xccdf/1.2"><TestResult>
{results}
</TestResult></Benchmark>
"""
RULE = ('<rule-result idref="xccdf_org.ssgproject.content_rule_{name}"{severity}>'
        "<result>{result}</result></rule-result>")


@pytest.mark.parametrize("results", [
    [("sshd_disable_root_login", ' severity="high"', "fail"),
     ("package_aide_installed", ' severity="unknown"', "error"),
     ("ensure_logrotate", "", "pass")],
    [("partition_for_tmp", "", "notapplicable")],
], ids=["failed-rules", "nothing-evaluated"])
def test_the_report_of_compliance_scan(tmp_path, results):
    xml = tmp_path / "results.xml"
    xml.write_text(XCCDF.format(results="\n".join(
        RULE.format(name=n, severity=s, result=r) for n, s, r in results)), encoding="utf-8")
    doc = run_writer("compliance-scan.sh", tmp_path / "out.json", xml)
    assert report_problems(doc) == []


def test_the_report_of_compliance_scan_for_results_it_cannot_parse(tmp_path):
    xml = tmp_path / "results.xml"
    xml.write_text("<Benchmark><TestResult>", encoding="utf-8")
    doc = run_writer("compliance-scan.sh", tmp_path / "out.json", xml)
    assert [f["id"] for f in doc["findings"]] == ["openscap.parse_error"]
    assert report_problems(doc) == []


def test_the_error_report_of_compliance_scan(tmp_path):
    match = re.search(r"emit_error\(\) \{.*?python3 -c '(.*?)' \\\n",
                      script_text("compliance-scan.sh"), re.S)
    assert match
    out = tmp_path / "out.json"
    subprocess.run([sys.executable, "-I", "-c", match.group(1), "oscap is not installed", str(out)],
                   check=True, timeout=30)
    assert report_problems(json.loads(out.read_text(encoding="utf-8"))) == []


def test_the_findings_of_verify_security_json(tmp_path):
    aide_report = tmp_path / "aide.json"
    aide_report.write_text(json.dumps({"source": "aide", "findings": [
        {"id": "aide.changes_detected", "title": "AIDE found filesystem changes",
         "severity": "high", "status": "unfixed", "source": "aide", "detail": "added: 1"}]}),
        encoding="utf-8")
    files = {
        "sysctl_deviations.txt": "net.ipv4.ip_forward\t1\t0\n",
        "ssh_deviations.txt": "passwordauthentication\tyes\tno\nx11forwarding\tyes\tno\n",
        "ssh_kbd_interactive_with_pam.txt": "1\n",
        "updates_deviations.txt": "APT::Periodic::Unattended-Upgrade\t0\t1\n",
        "aide_missing_db.txt": "1\n",
        "aide_report_path.txt": f"{aide_report}\n",
        "apparmor_findings.txt": "apparmor.complain_profiles\tmedium\t3 profiles in complain mode\n",
        "usbguard_findings.txt": "usbguard.not_running\tmedium\tUSBGuard installed but not running\n",
        "services_stopped.txt": "fail2ban.service\nsecurity-check.timer\n",
        "missing_pkgs.txt": "lynis\n",
        "firewall_inactive.txt": "1\n",
    }
    for name, text in files.items():
        (tmp_path / name).write_text(text, encoding="utf-8")
    doc = run_writer("verify-security-json.sh", tmp_path / "out.json", tmp_path)
    assert len(doc["findings"]) == 13
    assert "ssh.kbd_interactive_with_pam" in [f["id"] for f in doc["findings"]]
    assert findings_problems(doc["findings"]) == []


@pytest.mark.parametrize("error", ["Missing privilege separation directory: /run/sshd\n", ""])
def test_the_unreadable_ssh_configuration_finding_of_verify_security_json(tmp_path, error):
    # What the check hands its writer when sshd printed no configuration:
    # the flag and the first line sshd -T wrote, empty when it wrote none.
    files = {
        "ssh_config_unreadable.txt": "1",
        "ssh_config_error.txt": error,
    }
    for name, text in files.items():
        (tmp_path / name).write_text(text, encoding="utf-8")
    doc = run_writer("verify-security-json.sh", tmp_path / "out.json", tmp_path)
    found = [f for f in doc["findings"] if f["id"] == "ssh.config_unreadable"]
    assert len(found) == 1
    assert found[0]["severity"] == "high"
    assert found[0]["status"] == "unfixed"
    assert found[0]["source"] == "ssh"
    assert (error.strip() or "no message") in found[0]["title"]
    assert findings_problems(doc["findings"]) == []


def test_the_falco_alerts_finding_of_verify_security_json(tmp_path):
    # One alert as text and one as JSON, the examples of Falco's
    # documentation (channels.md), as journalctl --output=json prints them.
    alerts = [
        "10:20:05.408091526: Warning Sensitive file opened for reading by non-trusted "
        "program (user=root command=cat /etc/shadow file=/etc/shadow)",
        json.dumps({"output": "13:44:05.478445995: Critical A shell was spawned in a "
                    "container with an attached terminal", "priority": "Critical",
                    "rule": "Terminal shell in container", "source": "syscall"}),
    ]
    files = {
        "falco_journal.json": "".join(json.dumps({"MESSAGE": a}) + "\n" for a in alerts),
        "falco_units.txt": "falco-modern-bpf.service\n",
        "falco_since.txt": "2026-12-23 06:50:00 UTC",
        "falco_limit.txt": "10000",
    }
    for name, text in files.items():
        (tmp_path / name).write_text(text, encoding="utf-8")
    doc = run_writer("verify-security-json.sh", tmp_path / "out.json", tmp_path)
    assert [f["id"] for f in doc["findings"]] == ["falco.alerts"]
    assert findings_problems(doc["findings"]) == []


def test_the_findings_verify_security_json_writes_on_this_machine(tmp_path):
    """The whole script, on the machine the tests run on (CI)."""
    out = tmp_path / "report.json"
    subprocess.run(["bash", str(SCRIPTS / "verify-security-json.sh"), "--json-out", str(out)],
                   capture_output=True, text=True, timeout=60)
    doc = json.loads(out.read_text(encoding="utf-8"))
    assert findings_problems(doc["findings"]) == []


# verify-security-json.sh hands its AppArmor and USBGuard findings to its
# writer as lines of id, severity and title, each made with printf:
# apparmor_findings+=("$(printf '<id>\t<severity>\t<title>' ...)").
_PRINTF_FINDING = re.compile(r"""(apparmor|usbguard)_findings\+=\("\$\(printf '([^']*)'""")


def test_the_apparmor_and_usbguard_findings_of_verify_security_json(tmp_path):
    lines = {"apparmor": [], "usbguard": []}
    for kind, line in _PRINTF_FINDING.findall(script_text("verify-security-json.sh")):
        lines[kind].append(line.replace("\\t", "\t").replace("%s", "3"))
    for kind, written in lines.items():
        (tmp_path / f"{kind}_findings.txt").write_text(
            "".join(line + "\n" for line in written), encoding="utf-8")
    expected = [line.split("\t")[0] for kind in ("apparmor", "usbguard") for line in lines[kind]]
    assert {"apparmor.complain_profiles", "apparmor.disabled", "usbguard.not_running"} <= set(expected)
    doc = run_writer("verify-security-json.sh", tmp_path / "out.json", tmp_path)
    assert [f["id"] for f in doc["findings"]] == expected
    assert findings_problems(doc["findings"]) == []


# --- the backend's error documents --------------------------------------------

def test_the_backend_error_report_of_a_check_that_left_none(monkeypatch):
    def fails(cmd, **kwargs):
        return subprocess.CompletedProcess(cmd, 2, stdout="started\n", stderr="aide: not found\n")

    monkeypatch.setattr(backend.subprocess, "run", fails)
    doc = backend.run_aide_check()
    assert doc["error"] == "aide: not found" and doc["returncode"] == 2
    assert report_problems(doc) == []


def test_the_backend_error_report_of_a_missing_check(monkeypatch, tmp_path):
    monkeypatch.setattr(backend, "__file__", str(tmp_path / "backend" / "services.py"))
    doc = backend.run_process_check()
    assert doc == {"error": "verify-processes.sh not found", "findings": []}
    assert report_problems(doc) == []


# --- the words the scripts use ------------------------------------------------

PRODUCERS = ("provision-security.sh", "verify-security-json.sh", "verify-processes.sh",
             "check-aide.sh", "compliance-scan.sh")


def _literal_values(field):
    """Every literal value of a severity or status field in the producers:
    JSON and python ("severity": "high"), jq (severity: "high") and the
    positional severity of verify-processes.sh's add_finding."""
    values = set()
    for name in PRODUCERS:
        text = script_text(name)
        values.update(re.findall(rf'"?{field}"?\s*:\s*"([a-z]+)"', text))
        if field == "severity":
            values.update(re.findall(r"^\s*add_finding \S+ ([a-z]+) ", text, re.M))
    return values


def test_the_scripts_use_only_the_severities_of_the_model():
    values = _literal_values("severity")
    assert {"info", "low", "medium", "high"} <= values
    assert values <= set(SEVERITIES)


def test_the_scripts_use_only_the_statuses_of_the_model():
    values = _literal_values("status")
    assert {"ok", "unfixed"} <= values
    assert values <= set(STATUSES)


# --- what the check reports ---------------------------------------------------

GOOD = {"id": "ufw.enabled", "title": "UFW firewall enabled", "severity": "info",
        "status": "ok", "source": "ufw"}


@pytest.mark.parametrize("finding, expected", [
    ({k: v for k, v in GOOD.items() if k != "title"}, [Problem("finding.title", "is missing")]),
    ({**GOOD, "id": ""}, [Problem("finding.id", "is empty")]),
    ({**GOOD, "source": 7}, [Problem("finding.source", "is not a string")]),
    ({**GOOD, "severity": "critical"},
     [Problem("finding.severity", "is not one of info, low, medium, high")]),
    ({**GOOD, "status": "fixed"}, [Problem("finding.status", "is not one of ok, unfixed")]),
    ({**GOOD, "pid": 4711}, [Problem("finding.pid", "is not a string")]),
    ({**GOOD, "detail": None}, [Problem("finding.detail", "is not a string")]),
    ({**GOOD, "added_by_a_new_producer": [1]}, []),
    ("ufw.enabled", [Problem("finding", "is not an object")]),
], ids=["missing", "empty-id", "wrong-type", "severity", "status", "pid-number",
        "detail-null", "unknown-field", "not-an-object"])
def test_a_finding_the_model_does_not_accept(finding, expected):
    assert finding_problems(finding) == expected


def test_each_problem_names_where_it_is():
    findings = [GOOD, {**GOOD, "severity": 3}, None]
    assert findings_problems(findings) == [
        Problem("findings[1].severity", "is not a string"),
        Problem("findings[2]", "is not an object"),
    ]


@pytest.mark.parametrize("report, expected", [
    ({"source": "aide"}, [Problem("report.findings", "is missing")]),
    ({"findings": {}}, [Problem("report.findings", "is not a list")]),
    ({"findings": [], "checked": True}, [Problem("report.checked", "is not an integer")]),
    ({"findings": [], "returncode": "2"}, [Problem("report.returncode", "is not an integer")]),
    ({"findings": [{**GOOD, "id": 1}]}, [Problem("report.findings[0].id", "is not a string")]),
])
def test_a_report_the_model_does_not_accept(report, expected):
    assert report_problems(report) == expected


@pytest.mark.parametrize("value", [None, 0, "", [], [[]], {"findings": None}, b"x", 1.5])
def test_the_checks_never_raise(value):
    for check in (finding_problems, findings_problems, report_problems):
        assert isinstance(check(value), list)
