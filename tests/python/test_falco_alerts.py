"""The audit reports the alerts Falco raised (finding falco.alerts).

verify-security-json.sh, the check of the audit and of the daily timer,
reads the alerts of priority warning and above that the running Falco unit
wrote to the journal since the check before, and makes one finding of them.

The samples are Falco's own, in the forms Falco 0.45.2 writes
(userspace/engine/formats.cpp, falco_outputs.cpp, logger.cpp in
falcosecurity/falco at tag 0.45.2): the alert lines of its documentation
(content/en/docs/concepts/outputs/channels.md and formatting.md in
falcosecurity/falco-website at e1d50f2, 2026-12-18), the rule names and
priorities of falco-rules 5.2.0 (the rules Falco 0.45.2 ships,
cmake/modules/rules.cmake) and of security/config/falco_rules_local.yaml.
Each is wrapped the way journalctl --output=json prints an entry
(docs/JOURNAL_EXPORT_FORMATS.md of systemd 255).

Two seams: the script's JSON writer, run on the files the check hands it
(script_producers.run_writer), and the whole script with stubs of
systemctl and journalctl first in PATH. Falco itself is never needed.
"""

import json
import os
import re
import subprocess
from datetime import datetime, timedelta, timezone

import pytest

from backend.validation.documents import finding_problems
from script_producers import REPO_ROOT, SCRIPTS, run_writer

SINCE = "2026-12-23 06:50:00 UTC"
UNIT = "falco-modern-bpf.service"

# channels.md, "Standard Output". Falco 0.45.2 sends the same line to syslog
# (output_syslog::output sends the whole formatted message; the syslog
# example of channels.md leaves out its time and priority).
DOCS_TEXT_ALERT = (
    "10:20:05.408091526: Warning Sensitive file opened for reading by non-trusted "
    "program (user=root command=cat /etc/shadow file=/etc/shadow)"
)

# channels.md, "JSON Output" (json_output: true).
DOCS_JSON_ALERT = (
    '{"hostname":"falco-xczjd","output":"13:44:05.478445995: Critical A shell was spawned '
    "in a container with an attached terminal (user=root user_loginuid=-1 k8s.ns=default "
    "k8s.pod=kubecon container=ee97d9c4186f shell=sh parent=runc cmdline=sh -c clear; "
    "(bash || ash || sh) terminal=34816 container_id=ee97d9c4186f "
    'image=docker.io/library/alpine)","priority":"Critical","rule":"Terminal shell in '
    'container","source":"syscall","tags":["container","mitre_execution","shell"],'
    '"time":"2023-05-25T13:44:05.478445995Z", "output_fields": {"container.id":'
    '"ee97d9c4186f","container.image.repository":"docker.io/library/alpine","evt.time":'
    '1685022245478445995,"k8s.ns.name":"default","k8s.pod.name":"kubecon","proc.cmdline":'
    '"sh -c clear; (bash || ash || sh)","proc.name":"sh","proc.pname":"runc","proc.tty":'
    '34816,"user.loginuid":-1,"user.name":"root"}}'
)

# Falco's own log messages, which go to syslog as they are (logger.cpp):
# falco_outputs.cpp logs these at error and critical.
FALCO_LOG_ERROR = "Outputs queue out of memory. Drop event and continue on ..."
FALCO_LOG_CRITICAL = '"syslog" output timeout, all output channels are blocked'

# The metadata journalctl always prints with --output-fields (journalctl(1),
# systemd 249), values from the example of JOURNAL_EXPORT_FORMATS.md.
JOURNAL_FIELDS = {
    "__CURSOR": "s=739ad463348b4ceca5a9e69c95a3c93f;i=4ece7;b=6c7c6013a26343b29e964691ff25d04c;"
                "m=4fc72436e;t=4c508a72423d9;x=d3e5610681098c10;p=system.journal",
    "__REALTIME_TIMESTAMP": "1342540861416409",
    "__MONOTONIC_TIMESTAMP": "21415215982",
    "_BOOT_ID": "6c7c6013a26343b29e964691ff25d04c",
}


def text_alert(priority):
    """The documentation's text alert with another priority."""
    return DOCS_TEXT_ALERT.replace(": Warning ", f": {priority} ", 1)


def json_alert(rule, priority):
    """The documentation's JSON alert for another rule and priority."""
    alert = json.loads(DOCS_JSON_ALERT)
    alert["rule"] = rule
    alert["priority"] = priority
    alert["output"] = alert["output"].replace(": Critical ", f": {priority} ", 1)
    return json.dumps(alert, separators=(",", ":"))


def journal_line(message):
    """One line of journalctl --output=json; message is a string, a list of
    byte values (a value with non-printable or non-UTF-8 bytes) or None (a
    field over 4096 bytes without --all)."""
    return json.dumps({**JOURNAL_FIELDS, "MESSAGE": message}) + "\n"


# --- the JSON writer, on the files the check hands it -----------------------

def writer_finding(tmp_path, messages, units=(UNIT,), since=SINCE, limit=10000):
    (tmp_path / "falco_journal.json").write_text(
        "".join(journal_line(m) for m in messages), encoding="utf-8")
    (tmp_path / "falco_units.txt").write_text("".join(u + "\n" for u in units), encoding="utf-8")
    (tmp_path / "falco_since.txt").write_text(since, encoding="utf-8")
    (tmp_path / "falco_limit.txt").write_text(str(limit), encoding="utf-8")
    doc = run_writer("verify-security-json.sh", tmp_path / "out.json", tmp_path)
    found = [f for f in doc["findings"] if f["id"] == "falco.alerts"]
    assert len(found) <= 1
    return found[0] if found else None


def the_command(*units):
    return ("Read them with: sudo journalctl " + " ".join(f"--unit={u}" for u in units)
            + f' --since="{SINCE}" --priority=warning')


def test_no_alert_makes_no_finding(tmp_path):
    assert writer_finding(tmp_path, []) is None


def test_alerts_below_warning_make_no_finding(tmp_path):
    messages = [text_alert("Notice"), text_alert("Informational"), text_alert("Debug"),
                json_alert("Terminal shell in container", "Notice"),
                json_alert("Write Executable in Temp Directory", "Notice")]
    assert writer_finding(tmp_path, messages) is None


def test_falcos_own_log_messages_are_no_alerts(tmp_path):
    messages = [FALCO_LOG_ERROR, FALCO_LOG_CRITICAL, None, "", "{}", "{not json"]
    assert writer_finding(tmp_path, messages) is None


def test_one_warning(tmp_path):
    finding = writer_finding(tmp_path, [DOCS_TEXT_ALERT])
    assert finding == {
        "id": "falco.alerts",
        "title": f"Falco raised 1 alert since {SINCE}, the highest of priority Warning",
        "severity": "medium",
        "status": "unfixed",
        "source": "falco",
        "detail": "Falco wrote these alerts as text, which does not name the rule",
        "solution": the_command(UNIT),
    }
    assert finding_problems(finding) == []


@pytest.mark.parametrize("priority, severity", [
    ("Emergency", "high"), ("Alert", "high"), ("Critical", "high"),
    ("Error", "medium"), ("Warning", "medium"),
])
def test_the_severity_follows_the_highest_priority(tmp_path, priority, severity):
    finding = writer_finding(tmp_path, [text_alert("Warning"), text_alert(priority)])
    assert finding["severity"] == severity
    assert finding["title"].endswith(f", the highest of priority {priority}")


def test_a_critical_among_many(tmp_path):
    messages = ([DOCS_TEXT_ALERT] * 40 + [text_alert("Notice")] * 7
                + [DOCS_JSON_ALERT] + [text_alert("Error")] * 5)
    finding = writer_finding(tmp_path, messages)
    assert finding["title"] == f"Falco raised 46 alerts since {SINCE}, the highest of priority Critical"
    assert finding["severity"] == "high"
    assert finding["detail"] == ("Rules that fired most: Terminal shell in container (1); "
                                 "45 alerts were written as text, which does not name the rule")


def test_more_rules_than_the_finding_lists(tmp_path):
    messages = ([json_alert("Read sensitive file untrusted", "Warning")] * 5
                + [json_alert("Write to Sensitive File Under /etc", "Warning")] * 3
                + [json_alert("Drop and execute new binary in container", "Critical")] * 2
                + [json_alert("Execution from /dev/shm", "Warning")]
                + [json_alert("PTRACE attached to process", "Warning")])
    finding = writer_finding(tmp_path, messages)
    assert finding["title"] == f"Falco raised 12 alerts since {SINCE}, the highest of priority Critical"
    assert finding["detail"] == (
        "Rules that fired most: Read sensitive file untrusted (5), "
        "Write to Sensitive File Under /etc (3), "
        "Drop and execute new binary in container (2); 2 more rules fired")


def test_rules_with_the_same_count_are_listed_by_name(tmp_path):
    messages = [json_alert("PTRACE attached to process", "Warning"),
                json_alert("Execution from /dev/shm", "Warning"),
                json_alert("Find AWS Credentials", "Warning"),
                json_alert("Create Symlink Over Sensitive Files", "Warning")]
    finding = writer_finding(tmp_path, messages)
    assert finding["detail"] == (
        "Rules that fired most: Create Symlink Over Sensitive Files (1), "
        "Execution from /dev/shm (1), Find AWS Credentials (1); 1 more rule fired")


def test_the_text_of_an_alert_does_not_reach_the_finding(tmp_path):
    # Since Falco 0.45 a text alert carries quotes, backslashes and control
    # characters JSON-escaped (formatting.md, "Character encoding of field
    # values"); journalctl prints a value with a raw control character as
    # an array of its bytes (JOURNAL_EXPORT_FORMATS.md).
    escaped = text_alert("Critical").replace(
        "cat /etc/shadow", 'cat \\"/etc/sha\\ndow\\" \\u001b[31m\\\\')
    alert = json.loads(json_alert("Read sensitive file untrusted", "Warning"))
    alert["output"] += ' \u001b[31m "quoted" \n second line'
    alert["output_fields"]["proc.cmdline"] = 'cat "/etc/shadow"\n\u001b[0m'
    raw = list(text_alert("Error").replace("/etc/shadow", "/etc/sha\x1b[1mdow\"\n").encode())
    finding = writer_finding(tmp_path, [escaped, json.dumps(alert), raw])
    assert finding["title"] == f"Falco raised 3 alerts since {SINCE}, the highest of priority Critical"
    assert finding["detail"] == ("Rules that fired most: Read sensitive file untrusted (1); "
                                 "2 alerts were written as text, which does not name the rule")
    for field in ("title", "detail", "solution"):
        text = finding[field]
        assert text.isprintable(), field
        for piece in ("shadow", "sha", "cat ", "\\", "u001b", "[31m", "quoted", "second line"):
            assert piece not in text, (field, piece)


def test_a_rule_name_is_cut_to_its_length_and_characters(tmp_path):
    rule = "Shell\x1b[31m spawned; rm -rf / \u00e4" + "x" * 200
    finding = writer_finding(tmp_path, [json_alert(rule, "Warning")])
    match = re.fullmatch(r"Rules that fired most: (.*) \(1\)", finding["detail"])
    assert match, finding["detail"]
    name = match.group(1)
    assert len(name) == 64 and name.endswith("...")
    assert name.startswith("Shell??31m spawned? rm -rf / ?xxx")
    assert re.fullmatch(r"[A-Za-z0-9 _./:?-]+", name)


def test_the_count_says_when_it_reached_the_bound(tmp_path):
    finding = writer_finding(tmp_path, [DOCS_TEXT_ALERT] * 5, limit=5)
    assert finding["title"] == f"Falco raised at least 5 alerts since {SINCE}, the highest of priority Warning"


def test_the_command_names_every_unit_read(tmp_path):
    finding = writer_finding(tmp_path, [DOCS_TEXT_ALERT], units=(UNIT, "falco-kmod.service"))
    assert finding["solution"] == the_command(UNIT, "falco-kmod.service")


def test_without_the_journal_of_the_check_no_finding(tmp_path):
    (tmp_path / "falco_units.txt").write_text(UNIT + "\n", encoding="utf-8")
    (tmp_path / "falco_since.txt").write_text(SINCE, encoding="utf-8")
    (tmp_path / "falco_limit.txt").write_text("10000", encoding="utf-8")
    doc = run_writer("verify-security-json.sh", tmp_path / "out.json", tmp_path)
    assert [f for f in doc["findings"] if f["id"] == "falco.alerts"] == []


# --- the whole script, with systemctl and journalctl stubbed -----------------

SYSTEMCTL = """#!/usr/bin/env bash
dir="$(dirname "$0")"
unit="${@: -1}"
case "$1" in
  list-unit-files) grep -qxF -- "$unit" "$dir/installed" ;;
  is-enabled) grep -qxF -- "$unit" "$dir/installed" && echo enabled ;;
  is-active) grep -qxF -- "$unit" "$dir/active" ;;
  show) if [[ "$unit" == falco.service ]]; then cat "$dir/falco-id"; else echo "$unit"; fi ;;
  *) exit 0 ;;
esac
"""

JOURNALCTL = """#!/usr/bin/env bash
dir="$(dirname "$0")"
printf '%s\\n' "$@" >> "$dir/journalctl.calls"
cat "$dir/journal"
echo "$(cat "$dir/journalctl.stderr")" >&2
exit "$(cat "$dir/journalctl.rc")"
"""


def run_script(tmp_path, installed=(), active=(), messages=(), rc=0, stderr="",
               profile=None, schedule=None):
    stub = tmp_path / "stub"
    stub.mkdir()
    for name, text in (("systemctl", SYSTEMCTL), ("journalctl", JOURNALCTL)):
        (stub / name).write_text(text, encoding="utf-8")
        (stub / name).chmod(0o755)
    (stub / "installed").write_text("".join(u + "\n" for u in installed), encoding="utf-8")
    (stub / "active").write_text("".join(u + "\n" for u in active), encoding="utf-8")
    (stub / "falco-id").write_text(UNIT + "\n", encoding="utf-8")
    (stub / "journal").write_text("".join(journal_line(m) for m in messages), encoding="utf-8")
    (stub / "journalctl.rc").write_text(str(rc), encoding="utf-8")
    (stub / "journalctl.stderr").write_text(stderr, encoding="utf-8")
    settings = tmp_path / "settings.json"
    if schedule:
        settings.write_text(json.dumps({"timer.schedule": schedule}), encoding="utf-8")
    home = tmp_path / "home"
    home.mkdir()
    env = {**os.environ, "PATH": f"{stub}{os.pathsep}{os.environ['PATH']}", "HOME": str(home),
           "LS_DEFAULTS_FILE": str(tmp_path / "no-defaults"), "LS_SETTINGS_FILE": str(settings)}
    env.pop("LS_PROFILE", None)
    if profile:
        env["LS_PROFILE"] = profile
    out = tmp_path / "report.json"
    started = datetime.now(timezone.utc)
    proc = subprocess.run(["bash", str(SCRIPTS / "verify-security-json.sh"), "--json-out", str(out)],
                          capture_output=True, text=True, timeout=120, env=env, cwd=REPO_ROOT)
    calls = stub / "journalctl.calls"
    args = calls.read_text(encoding="utf-8").splitlines() if calls.exists() else None
    doc = json.loads(out.read_text(encoding="utf-8"))
    found = [f for f in doc["findings"] if f["id"] == "falco.alerts"]
    return proc, args, found, started


FALCO_UNITS = ("falco.service", "falco-modern-bpf.service")


def since_of(args):
    (value,) = [a[len("--since="):] for a in args if a.startswith("--since=")]
    return datetime.strptime(value, "%Y-%m-%d %H:%M:%S UTC").replace(tzinfo=timezone.utc)


def test_the_check_reads_the_journal_of_the_running_falco_unit(tmp_path):
    proc, args, found, started = run_script(
        tmp_path, installed=FALCO_UNITS, active=FALCO_UNITS,
        messages=[DOCS_TEXT_ALERT, DOCS_JSON_ALERT, FALCO_LOG_ERROR])
    assert proc.returncode == 1, proc.stdout + proc.stderr
    assert args is not None, proc.stdout
    assert "Falco raised 2 alerts since " in proc.stdout
    # falco.service is an alias of the driver unit: the journal is read once,
    # under the driver unit's own name.
    assert [a for a in args if a.startswith("--unit=")] == [f"--unit={UNIT}"]
    for option in ("--output=json", "--output-fields=MESSAGE", "--all", "--quiet",
                   "--no-pager", "--priority=warning", "--reverse", "--lines=10000"):
        assert option in args, option
    expected = started - timedelta(days=1, minutes=10)
    assert abs((since_of(args) - expected).total_seconds()) < 120
    (finding,) = found
    assert finding["title"].startswith("Falco raised 2 alerts since ")
    assert finding["title"].endswith(", the highest of priority Critical")
    assert finding["severity"] == "high"
    assert finding["solution"].startswith(f"Read them with: sudo journalctl --unit={UNIT} --since=")


def test_a_weekly_schedule_looks_back_seven_days(tmp_path):
    _, args, _, started = run_script(
        tmp_path, installed=FALCO_UNITS, active=FALCO_UNITS, schedule="weekly-sun-03:00")
    expected = started - timedelta(days=7, minutes=10)
    assert abs((since_of(args) - expected).total_seconds()) < 120


def test_no_alert_in_the_journal_makes_no_finding(tmp_path):
    proc, args, found, _ = run_script(
        tmp_path, installed=FALCO_UNITS, active=FALCO_UNITS, messages=[text_alert("Notice")])
    assert args is not None
    assert found == []
    assert proc.returncode in (0, 1)


def test_an_unreadable_journal_makes_no_finding_and_no_error(tmp_path):
    proc, args, found, _ = run_script(
        tmp_path, installed=FALCO_UNITS, active=FALCO_UNITS, messages=[DOCS_TEXT_ALERT],
        rc=1, stderr="No journal files were opened due to insufficient permissions.")
    assert args is not None
    assert found == []
    assert proc.returncode in (0, 1), proc.stdout + proc.stderr
    assert "could not be read" in proc.stdout


def test_falco_not_installed(tmp_path):
    proc, args, found, _ = run_script(tmp_path, messages=[DOCS_TEXT_ALERT])
    assert args is None
    assert found == []
    assert proc.returncode in (0, 1)


def test_falco_installed_and_not_running(tmp_path):
    proc, args, found, _ = run_script(tmp_path, installed=FALCO_UNITS, messages=[DOCS_TEXT_ALERT])
    assert args is None
    assert found == []
    # The service check reports the stopped Falco, once.
    doc = json.loads((tmp_path / "report.json").read_text(encoding="utf-8"))
    ids = [f["id"] for f in doc["findings"]]
    assert [i for i in ids if i.startswith(("service.not_running.falco", "falco."))] == [
        "service.not_running.falco.service"]


def test_falco_not_expected_by_the_profile(tmp_path):
    _, args, found, _ = run_script(
        tmp_path, installed=FALCO_UNITS, active=FALCO_UNITS, messages=[DOCS_TEXT_ALERT],
        profile="minimal")
    assert args is None
    assert found == []


def test_the_period_covers_the_late_start_of_the_timer():
    """The check looks back one period of the timer plus the delay the timer
    may add (RandomizedDelaySec), so two runs leave no gap between them."""
    timer = (REPO_ROOT / "security" / "systemd" / "security-check.timer").read_text(encoding="utf-8")
    assert re.search(r"^RandomizedDelaySec=10m$", timer, re.M)
    assert re.search(r"^OnCalendar=\*-\*-\* 07:00:00$", timer, re.M)
    script = (SCRIPTS / "verify-security-json.sh").read_text(encoding="utf-8")
    assert re.search(r"^FALCO_LATE_START_MINUTES=10$", script, re.M)
