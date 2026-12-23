"""The preview says in words what the SSH baseline switches off.

harden installs security/config/ssh/00-linux-setup.conf as
/etc/ssh/sshd_config.d/00-linux-setup.conf. The drop-in sets
PasswordAuthentication no and PermitRootLogin no (tests/bats/ssh_baseline.bats
checks its directives): on a machine reached over SSH only with a password,
or only as root, applying it ends that access. The plan lists the file, and
format_plan() is the preview the harden consent dialog and the CLI show.
The plan runs without root and changes nothing.
"""

import pytest

from backend import linux_setup_backend as backend
from gui import consent

SSH_DROPIN = "/etc/ssh/sshd_config.d/00-linux-setup.conf"
SYSCTL_DROPIN = "/etc/sysctl.d/99-linux-setup.conf"
# PermitRootLogin no keeps root out with a key too (sshd_config(5)).
SSH_NOTE = (
    "Switches off password login and root login over SSH "
    "(PasswordAuthentication no, PermitRootLogin no). Key login as a user "
    "other than root must work before applying: on a machine reached over "
    "SSH only with a password or only as root, applying ends that access."
)


def _action(plan, target):
    matches = [a for a in plan["actions"] if a.get("target") == target]
    assert len(matches) == 1, (target, plan)
    return matches[0]


@pytest.mark.parametrize("profile", ["desktop", "server", "minimal"])
def test_the_ssh_drop_in_entry_of_the_plan_and_its_preview(profile):
    plan = backend.run_plan(profile)
    assert "error" not in plan, plan
    ssh = _action(plan, SSH_DROPIN)
    assert ssh["type"] == "config"
    assert ssh["action"] in ("create", "update", "unchanged")
    assert ssh["detail"].endswith("/security/config/ssh/00-linux-setup.conf")
    # The entry says in words what the drop-in switches off, and the
    # preview prints it under the entry.
    assert ssh["note"] == SSH_NOTE
    lines = consent.format_plan(plan).splitlines()
    ssh_line = next(i for i, line in enumerate(lines) if SSH_DROPIN in line)
    assert lines[ssh_line + 1] == f"    Note: {SSH_NOTE}"
    # The sysctl baseline is listed as a file and nothing more.
    assert "note" not in _action(plan, SYSCTL_DROPIN)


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
