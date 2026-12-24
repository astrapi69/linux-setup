"""The preview says in words what the SSH baseline switches off, and whether
harden applies it.

harden installs security/config/ssh/00-linux-setup.conf as
/etc/ssh/sshd_config.d/00-linux-setup.conf. The drop-in sets
PasswordAuthentication no and PermitRootLogin no (tests/bats/ssh_baseline.bats
checks its directives): on a machine reached over SSH only with a password,
or only as root, applying it ends that access. So harden applies it only
when scripts/check-ssh-key-login.sh says that the invoking user can log in
over SSH with a key, and leaves SSH as it is otherwise.

The plan lists the file, and format_plan() is the preview the harden
consent dialog and the CLI show. Here the plan runs without root, as it
does for a user's own preview: it cannot ask the check (sshd -T needs
root), so its note says that harden decides. Without an SSH server it says
that harden leaves SSH as it is. tests/bats/ssh_key_login.bats checks the
plan as root, as the daemon's Preview makes it.
"""

import configparser
import os
import re

import pytest

from backend import services as backend
from gui import consent
from script_producers import REPO_ROOT

SSH_DROPIN = "/etc/ssh/sshd_config.d/00-linux-setup.conf"
SYSCTL_DROPIN = "/etc/sysctl.d/99-linux-setup.conf"
# What the drop-in's MaxAuthTries and the Fail2ban jail mean for the next
# login, and what to do: one sentence in provision-security.sh
# (SSH_SECOND_SESSION_NOTE) that the note, the log of harden and the
# Hardening Guide say alike.
SECOND_SESSION_NOTE = (
    "The drop-in also allows 3 authentication attempts per connection "
    "(MaxAuthTries 3), and the Fail2ban jail of linux-setup bans an address "
    "for 24 hours after 3 failed logins within 10 minutes: a client that "
    "offers several other keys first can be cut off and banned. Before you "
    "close the session you work in, log in again with your key in a second "
    "session; reloading sshd leaves open sessions running."
)
# PermitRootLogin no keeps root out with a key too (sshd_config(5)).
SSH_NOTE = (
    "Switches off password login and root login over SSH "
    "(PasswordAuthentication no, PermitRootLogin no). Key login as a user "
    "other than root must work before applying: on a machine reached over "
    "SSH only with a password or only as root, applying ends that access. "
    + SECOND_SESSION_NOTE
)
NOT_CHECKED = (
    " harden applies it only when the invoking user can log in over SSH with "
    "a key (scripts/check-ssh-key-login.sh) and leaves SSH as it is "
    "otherwise; this preview ran without root and could not check that."
)
NO_SERVER_NOTE = (
    "Not applied: no SSH server is installed here (sshd not found), so harden "
    "leaves SSH as it is and there is no SSH login to change. Run harden again "
    "after installing openssh-server to apply the SSH baseline."
)


def _action(plan, target):
    matches = [a for a in plan["actions"] if a.get("target") == target]
    assert len(matches) == 1, (target, plan)
    return matches[0]


@pytest.fixture
def sshd(tmp_path, monkeypatch):
    """An SSH server: an sshd first in PATH that logs its calls."""
    calls = tmp_path / "sshd-calls.log"
    calls.write_text("", encoding="utf-8")
    stub = tmp_path / "bin" / "sshd"
    stub.parent.mkdir()
    stub.write_text(f"#!/usr/bin/env bash\nprintf '%s\\n' \"$*\" >> '{calls}'\nexit 0\n",
                    encoding="utf-8")
    stub.chmod(0o755)
    monkeypatch.setenv("PATH", f"{stub.parent}{os.pathsep}{os.environ['PATH']}")
    return calls


@pytest.fixture
def no_sshd(monkeypatch):
    """No SSH server: PATH without a directory that holds an sshd."""
    path = [d for d in os.environ["PATH"].split(os.pathsep)
            if d and not os.access(os.path.join(d, "sshd"), os.X_OK)]
    monkeypatch.setenv("PATH", os.pathsep.join(path))


@pytest.mark.parametrize("profile", ["desktop", "server", "minimal"])
def test_the_ssh_drop_in_entry_of_a_preview_without_root(sshd, profile):
    if os.geteuid() == 0:
        pytest.skip("the preview as root asks the check (tests/bats/ssh_key_login.bats)")
    plan = backend.run_plan(profile)
    assert "error" not in plan, plan
    ssh = _action(plan, SSH_DROPIN)
    assert ssh["type"] == "config"
    assert ssh["action"] in ("create", "update", "unchanged")
    assert ssh["detail"].endswith("/security/config/ssh/00-linux-setup.conf")
    # The entry says in words what the drop-in switches off and that harden
    # applies it only after the check, and the preview prints it under the
    # entry.
    assert ssh["note"] == SSH_NOTE + NOT_CHECKED
    lines = consent.format_plan(plan).splitlines()
    ssh_line = next(i for i, line in enumerate(lines) if SSH_DROPIN in line)
    assert lines[ssh_line + 1] == f"    Note: {SSH_NOTE + NOT_CHECKED}"
    # Without root the plan does not ask sshd at all.
    assert sshd.read_text(encoding="utf-8") == ""
    # The sysctl baseline is listed as a file and nothing more.
    assert "note" not in _action(plan, SYSCTL_DROPIN)


@pytest.mark.parametrize("profile", ["desktop", "server", "minimal"])
def test_without_an_ssh_server_the_preview_says_that_ssh_stays_as_it_is(no_sshd, profile):
    plan = backend.run_plan(profile)
    assert "error" not in plan, plan
    ssh = _action(plan, SSH_DROPIN)
    assert (ssh["type"], ssh["action"]) == ("config", "unchanged")
    assert ssh["detail"].endswith("/security/config/ssh/00-linux-setup.conf")
    assert ssh["note"] == NO_SERVER_NOTE
    lines = consent.format_plan(plan).splitlines()
    ssh_line = next(i for i, line in enumerate(lines) if SSH_DROPIN in line)
    assert lines[ssh_line].startswith(f"  [unchanged] {SSH_DROPIN} ")
    assert lines[ssh_line + 1] == f"    Note: {NO_SERVER_NOTE}"


def test_the_preview_prints_a_note_under_its_action_and_nothing_without_one():
    plan = {
        "mode": "plan",
        "profile": "desktop",
        "actions": [
            {"type": "config", "target": SSH_DROPIN, "action": "create",
             "detail": "/repo/security/config/ssh/00-linux-setup.conf",
             "note": "what the change means for the user"},
            {"type": "config", "target": SYSCTL_DROPIN, "action": "create",
             "detail": "/repo/security/config/sysctl-hardening.conf"},
        ],
    }
    lines = consent.format_plan(plan).splitlines()
    ssh_line = next(i for i, line in enumerate(lines) if SSH_DROPIN in line)
    sysctl_line = next(i for i, line in enumerate(lines) if SYSCTL_DROPIN in line)
    assert lines[ssh_line + 1] == "    Note: what the change means for the user"
    assert "Note:" not in lines[sysctl_line + 1]


def test_the_second_session_note_is_one_sentence_for_the_note_the_log_and_the_guide():
    script = (REPO_ROOT / "scripts" / "provision-security.sh").read_text(encoding="utf-8")
    defined = re.findall(r'^SSH_SECOND_SESSION_NOTE="([^"$`\\]*)"$', script, re.MULTILINE)
    assert defined == [SECOND_SESSION_NOTE]
    # The note of the preview carries it, and harden logs it after the
    # reload (tests/bats/ssh_key_login.bats sees both).
    assert re.search(r'^SSH_BASELINE_NOTE=".*\$\{SSH_SECOND_SESSION_NOTE\}"$', script, re.MULTILINE)
    assert re.search(r'^ +log "\$SSH_SECOND_SESSION_NOTE"$', script, re.MULTILINE)
    guide = (REPO_ROOT / "docs" / "wiki" / "Hardening-Guide.md").read_text(encoding="utf-8")
    assert SECOND_SESSION_NOTE in guide


def test_the_second_session_note_states_the_values_of_the_drop_in_and_the_jail():
    dropin = (REPO_ROOT / "security" / "config" / "ssh" / "00-linux-setup.conf").read_text(
        encoding="utf-8")
    assert re.findall(r"^MaxAuthTries (\S+)$", dropin, re.MULTILINE) == ["3"]
    jail = configparser.ConfigParser(interpolation=None)
    jail.read(REPO_ROOT / "security" / "config" / "fail2ban" / "jail.local", encoding="utf-8")
    sshd = jail["sshd"]
    # findtime comes from the DEFAULT section, as Fail2ban reads it.
    assert (sshd["maxretry"], sshd["bantime"], sshd["findtime"]) == ("3", "24h", "10m")
    assert "allows 3 authentication attempts per connection (MaxAuthTries 3)" in SECOND_SESSION_NOTE
    assert "for 24 hours after 3 failed logins within 10 minutes" in SECOND_SESSION_NOTE
