"""The SSH findings of the baseline check and the fix for password login.

verify-security-json.sh compares the effective sshd configuration (sshd -T)
with the baseline and reports one finding per deviating key. The GUI offers
Apply Fix only for a finding whose id has a fix (gui/findings_logic.py), and
the one SSH fix is ssh.password_auth_enabled. The check runs here with a
stub sshd first in PATH that prints the effective configuration in the shape
sshd -T writes it: a lowercase keyword, a space, the value (sshd(8)).
"""

import json
import os
import subprocess
from pathlib import Path

from gui import findings_logic

REPO_ROOT = Path(__file__).resolve().parents[2]
CHECK = REPO_ROOT / "scripts" / "verify-security-json.sh"


def _ssh_findings(tmp_path, effective):
    """The findings of source ssh of one check run, by id."""
    stub = tmp_path / "stub"
    stub.mkdir()
    effective_file = tmp_path / "sshd-T.txt"
    effective_file.write_text(effective, encoding="utf-8")
    sshd = stub / "sshd"
    sshd.write_text(
        "#!/usr/bin/env bash\n"
        f'if [ "$1" = "-T" ]; then cat "{effective_file}"; fi\n'
        "exit 0\n",
        encoding="utf-8",
    )
    sshd.chmod(0o755)
    out = tmp_path / "report.json"
    env = dict(os.environ)
    env["PATH"] = f"{stub}:{env.get('PATH', '')}"
    env["LS_DEFAULTS_FILE"] = str(tmp_path / "no-defaults")
    result = subprocess.run(
        ["bash", str(CHECK), "--json-out", str(out)],
        capture_output=True, text=True, timeout=60, env=env,
    )
    assert result.returncode in (0, 1), result.stderr
    doc = json.loads(out.read_text(encoding="utf-8"))
    return {f["id"]: f for f in doc["findings"] if f.get("source") == "ssh"}


def _finding(finding_id, title, severity):
    return {finding_id: {"id": finding_id, "title": title, "severity": severity,
                         "status": "unfixed", "source": "ssh"}}


def test_each_ssh_deviation_keeps_its_title_and_severity_under_its_id(tmp_path):
    found = _ssh_findings(
        tmp_path,
        "port 22\npermitrootlogin yes\npasswordauthentication yes\n"
        "maxauthtries 6\nx11forwarding yes\n",
    )
    expected = {}
    expected.update(_finding("ssh.permitrootlogin",
                             "sshd permitrootlogin=yes (expected no)", "high"))
    # PIN: password login is reported under ssh.<key>, an id no fix has.
    expected.update(_finding("ssh.passwordauthentication",
                             "sshd passwordauthentication=yes (expected no)", "high"))
    expected.update(_finding("ssh.maxauthtries",
                             "sshd maxauthtries=6 (expected 3)", "medium"))
    expected.update(_finding("ssh.x11forwarding",
                             "sshd x11forwarding=yes (expected no)", "medium"))
    assert found == expected


def test_the_password_login_finding_is_the_one_its_fix_belongs_to(tmp_path):
    found = _ssh_findings(
        tmp_path,
        "permitrootlogin no\npasswordauthentication yes\nmaxauthtries 3\nx11forwarding no\n",
    )
    assert len(found) == 1
    (finding_id,) = found
    # PIN: the GUI offers no fix for the finding the check reports.
    assert finding_id == "ssh.passwordauthentication"
    assert not findings_logic.is_fixable(finding_id)


def test_no_password_login_finding_when_password_login_is_off(tmp_path):
    found = _ssh_findings(
        tmp_path,
        "permitrootlogin no\npasswordauthentication no\nmaxauthtries 3\nx11forwarding no\n",
    )
    assert found == {}
