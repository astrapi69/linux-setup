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


def test_bus_config_no_longer_allows_any_sender():
    """Fixed: context="default" policy removed from D-Bus bus config."""
    bus_conf = (REPO_ROOT / "packaging" / "dbus" / "org.astrapi.LinuxSetup1.conf").read_text(encoding="utf-8")
    assert 'context="default"' not in bus_conf, "bus config should not allow any local sender"