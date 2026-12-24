"""The polkit policy that declares the daemon's actions, and where harden
installs it.

packaging/polkit/org.astrapi.linux-setup.policy is installed by harden to
/usr/share/polkit-1/actions/ (scripts/provision-security.sh). Its elements
are those of polkit(8), "DECLARING ACTIONS": each action's defaults
(allow_any, allow_inactive, allow_active) and its annotations (annotate,
the key as an attribute and the value as the element's text, as the DTD
/usr/share/polkit-1/policyconfig-1.dtd declares it). No test here talks to
polkit.
"""

import xml.etree.ElementTree as ET
from pathlib import Path

from backend import linux_setupd

REPO_ROOT = Path(__file__).resolve().parents[2]
POLICY = REPO_ROOT / "packaging" / "polkit" / "org.astrapi.linux-setup.policy"
PROVISION = REPO_ROOT / "scripts" / "provision-security.sh"

READ = "org.astrapi.linux-setup.read"
MANAGE = "org.astrapi.linux-setup.manage"
# polkit(8), "Known annotations": a subject authorized for an action with
# this annotation is also authorized for each action its value names.
IMPLY = "org.freedesktop.policykit.imply"

INSTALL_POLICY = "/usr/share/polkit-1/actions/org.astrapi.linux-setup.policy"
INSTALL_DAEMON_CODE = 'install_code_tree "${REPO_ROOT}/backend"'
RESTART_DAEMON = "systemctl restart linux-setupd.service"


def _actions():
    root = ET.parse(POLICY).getroot()
    return {action.get("id"): action for action in root.findall("action")}


def _defaults(action):
    return {child.tag: (child.text or "").strip() for child in action.find("defaults")}


def _annotations(action):
    return {a.get("key"): (a.text or "").split() for a in action.findall("annotate")}


def test_manage_asks_an_administrator_in_an_active_session_and_refuses_elsewhere():
    assert _defaults(_actions()[MANAGE]) == {
        "allow_any": "no",
        "allow_inactive": "no",
        "allow_active": "auth_admin_keep",
    }


def test_the_policy_declares_read_and_manage():
    assert sorted(_actions()) == [MANAGE, READ]


def test_read_has_the_defaults_of_manage():
    actions = _actions()
    assert _defaults(actions[READ]) == _defaults(actions[MANAGE])


def test_manage_implies_read_and_read_implies_nothing():
    actions = _actions()
    assert _annotations(actions[MANAGE]) == {IMPLY: [READ]}
    assert _annotations(actions[READ]) == {}


def test_the_daemon_asks_only_for_actions_the_policy_declares():
    asked = {action for action in linux_setupd.AUTHORIZATION.values() if action is not None}
    assert asked == set(_actions())


def test_harden_installs_the_policy_before_the_daemons_code():
    # A daemon whose new code asks for an action the installed policy does
    # not declare would be refused by polkit for every such call: the policy
    # goes first, and the running daemon's actions are in it either way.
    script = PROVISION.read_text(encoding="utf-8")
    assert script.count(INSTALL_DAEMON_CODE) == 1
    assert script.index(INSTALL_POLICY) < script.index(INSTALL_DAEMON_CODE)


def test_harden_installs_the_policy_before_it_restarts_the_daemon():
    script = PROVISION.read_text(encoding="utf-8")
    assert script.count(INSTALL_POLICY) == 1
    assert script.count(RESTART_DAEMON) == 1
    assert script.index(INSTALL_POLICY) < script.index(RESTART_DAEMON)
