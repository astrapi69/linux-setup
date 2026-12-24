"""The SSH findings of the baseline check and the fix for password login.

verify-security-json.sh compares the effective sshd configuration (sshd -T)
with the baseline and reports one finding per deviating key. The GUI offers
Apply Fix only for a finding whose id has a fix (gui/findings_logic.py), and
the one SSH fix is ssh.password_auth_enabled. The check runs here with a
stub sshd first in PATH that prints the effective configuration in the shape
sshd -T writes it: a lowercase keyword, a space, the value (sshd(8)).

Password login has a second way in: with UsePAM yes, keyboard-interactive
authentication asks PAM, which usually asks for the password, so "you
should disable either PasswordAuthentication or KbdInteractiveAuthentication"
(sshd_config(5), OpenSSH 10.2p1). sshd -T prints kbdinteractiveauthentication
always and usepam only when sshd was built with PAM (servconf.c, dump_config,
OpenSSH 10.2p1). The check reports ssh.kbd_interactive_with_pam when both are
yes; it has no fix. Its detail says how to reload sshd: with the SSH unit
systemd has loaded on the host, ssh.service or sshd.service, which a stub
systemctl reports here (systemctl show -p LoadState --value, systemctl(1)).
"""

import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest

from gui import findings_logic

REPO_ROOT = Path(__file__).resolve().parents[2]
CHECK = REPO_ROOT / "scripts" / "verify-security-json.sh"

# The four keys of the baseline, as the baseline sets them.
BASELINE = "permitrootlogin no\npasswordauthentication no\nmaxauthtries 3\nx11forwarding no\n"

def kbd_pam_finding(reload="sudo systemctl reload ssh.service"):
    """The keyboard-interactive finding, its detail with the reload command."""
    return {
        "id": "ssh.kbd_interactive_with_pam",
        "title": ("sshd allows password login through PAM: kbdinteractiveauthentication=yes "
                  "with usepam=yes (expected kbdinteractiveauthentication no)"),
        "detail": ("With UsePAM yes, keyboard-interactive authentication asks PAM, and PAM "
                   "usually asks for the account's password, so a password login over SSH "
                   "stays possible even with PasswordAuthentication no (sshd_config(5)). "
                   "Set KbdInteractiveAuthentication no in the sshd configuration: sshd takes "
                   "the first value it reads, and on Debian and Ubuntu the files in "
                   "/etc/ssh/sshd_config.d/ are read before /etc/ssh/sshd_config. Then run "
                   f"sudo sshd -t, {reload} and confirm with sudo sshd -T. Ubuntu's shipped "
                   "/etc/ssh/sshd_config sets KbdInteractiveAuthentication no."),
        "severity": "medium",
        "status": "unfixed",
        "source": "ssh",
    }


KBD_PAM_FINDING = kbd_pam_finding()

# The real systemctl, for every call the stub does not answer itself.
REAL_SYSTEMCTL = shutil.which("systemctl")


def _ssh_findings(tmp_path, effective, ssh_unit="ssh.service"):
    """The findings of source ssh of one check run, by id. systemd has
    loaded the unit ssh_unit, and no SSH unit when it is empty."""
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
    other = f'exec "{REAL_SYSTEMCTL}" "$@"\n' if REAL_SYSTEMCTL else "exit 3\n"
    systemctl = stub / "systemctl"
    systemctl.write_text(
        "#!/usr/bin/env bash\n"
        'if [ "$1" = show ] && [ "$2" = -p ] && [ "$3" = LoadState ]; then\n'
        f'  if [ "${{@: -1}}" = "{ssh_unit}" ]; then echo loaded; else echo not-found; fi\n'
        "  exit 0\n"
        "fi\n"
        + other,
        encoding="utf-8",
    )
    systemctl.chmod(0o755)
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
    # Password login carries the id of its fix; the other keys keep ssh.<key>.
    expected.update(_finding("ssh.password_auth_enabled",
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
    # The GUI offers the fix for the finding the check reports.
    assert finding_id == "ssh.password_auth_enabled"
    assert findings_logic.is_fixable(finding_id)


def test_no_password_login_finding_when_password_login_is_off(tmp_path):
    found = _ssh_findings(
        tmp_path,
        "permitrootlogin no\npasswordauthentication no\nmaxauthtries 3\nx11forwarding no\n",
    )
    assert found == {}


# --- keyboard-interactive login through PAM -----------------------------------

def test_keyboard_interactive_login_with_pam(tmp_path):
    found = _ssh_findings(tmp_path, BASELINE + "usepam yes\nkbdinteractiveauthentication yes\n")
    assert found == {"ssh.kbd_interactive_with_pam": KBD_PAM_FINDING}
    # The decision is a finding only: the GUI offers Details, not Apply Fix.
    assert not findings_logic.is_fixable("ssh.kbd_interactive_with_pam")


@pytest.mark.parametrize("ssh_unit, reload", [
    ("ssh.service", "sudo systemctl reload ssh.service"),
    ("sshd.service", "sudo systemctl reload sshd.service"),
    # Without an SSH unit systemd knows, the detail names no unit.
    ("", "reload sshd"),
], ids=["ssh.service", "sshd.service", "no-unit"])
def test_the_keyboard_interactive_finding_names_the_reload_of_the_hosts_ssh_unit(
        tmp_path, ssh_unit, reload):
    found = _ssh_findings(tmp_path, BASELINE + "usepam yes\nkbdinteractiveauthentication yes\n",
                          ssh_unit=ssh_unit)
    assert found == {"ssh.kbd_interactive_with_pam": kbd_pam_finding(reload)}


def test_password_login_and_keyboard_interactive_login_with_pam(tmp_path):
    found = _ssh_findings(
        tmp_path,
        "permitrootlogin no\npasswordauthentication yes\nmaxauthtries 3\nx11forwarding no\n"
        "usepam yes\nkbdinteractiveauthentication yes\n",
    )
    assert sorted(found) == ["ssh.kbd_interactive_with_pam", "ssh.password_auth_enabled"]
    assert found["ssh.kbd_interactive_with_pam"] == KBD_PAM_FINDING


@pytest.mark.parametrize("effective", [
    "usepam yes\nkbdinteractiveauthentication no\n",
    "usepam no\nkbdinteractiveauthentication yes\n",
    # An sshd built without PAM prints no usepam line.
    "kbdinteractiveauthentication yes\n",
    "usepam yes\n",
], ids=["kbd-off", "pam-off", "no-pam-in-sshd", "kbd-not-reported"])
def test_no_keyboard_interactive_finding_unless_both_are_on(tmp_path, effective):
    assert _ssh_findings(tmp_path, BASELINE + effective) == {}
