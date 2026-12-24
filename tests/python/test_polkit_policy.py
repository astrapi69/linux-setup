"""The polkit policy that declares the daemon's actions, and where harden
installs it.

packaging/polkit/org.astrapi.linux-setup.policy is installed by harden to
/usr/share/polkit-1/actions/ (scripts/provision-security.sh). Its elements
are those of polkit(8), "DECLARING ACTIONS": each action's defaults
(allow_any, allow_inactive, allow_active). No test here talks to polkit.
"""

import xml.etree.ElementTree as ET
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
POLICY = REPO_ROOT / "packaging" / "polkit" / "org.astrapi.linux-setup.policy"
PROVISION = REPO_ROOT / "scripts" / "provision-security.sh"

MANAGE = "org.astrapi.linux-setup.manage"

INSTALL_POLICY = "/usr/share/polkit-1/actions/org.astrapi.linux-setup.policy"
RESTART_DAEMON = "systemctl restart linux-setupd.service"


def _actions():
    root = ET.parse(POLICY).getroot()
    return {action.get("id"): action for action in root.findall("action")}


def _defaults(action):
    return {child.tag: (child.text or "").strip() for child in action.find("defaults")}


def test_manage_asks_an_administrator_in_an_active_session_and_refuses_elsewhere():
    assert _defaults(_actions()[MANAGE]) == {
        "allow_any": "no",
        "allow_inactive": "no",
        "allow_active": "auth_admin_keep",
    }


def test_harden_installs_the_policy_before_it_restarts_the_daemon():
    script = PROVISION.read_text(encoding="utf-8")
    assert script.count(INSTALL_POLICY) == 1
    assert script.count(RESTART_DAEMON) == 1
    assert script.index(INSTALL_POLICY) < script.index(RESTART_DAEMON)
