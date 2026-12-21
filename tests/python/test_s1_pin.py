"""Fix test for security advisory S1 (GHSA-84vc-8hmg-9r7j): D-Bus daemon
no longer allows any local sender to call root-level methods.

RL-002 commit 2: flips the pin assertion — the bus configuration no longer
grants send_destination to every local user (context="default" removed);
only root may own and call the service. GREEN after the fix commit.
Do NOT publish this test or its PoC in public texts before the advisory
is published (AG-117).
"""

import re
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def test_bus_config_default_policy_allows_calls_but_not_ownership():
    """Contract updated by issue #62: unprivileged users may CALL the service
    (the GUI needs this), while polkit gates state-changing methods and only
    root may own the name. The old S1 pin (no default policy at all) is
    superseded: it broke the GUI for non-root users."""
    bus_conf = (REPO_ROOT / "packaging" / "dbus" / "org.astrapi.LinuxSetup1.conf").read_text(encoding="utf-8")
    assert 'context="default"' in bus_conf, "users must be able to call the service"
    default_block = bus_conf.split('context="default"', 1)[1]
    assert 'allow own=' not in default_block, "default policy must not allow owning the name"
    assert 'send_destination="org.astrapi.LinuxSetup1"' in default_block