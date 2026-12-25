"""The daemon's bus configuration: every local user may call the service,
only root may own its name.

The bus lets a call through; what a caller may do is decided inside the
daemon, which asks polkit before it serves a call.
"""

import re
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def test_bus_config_default_policy_allows_calls_but_not_ownership():
    """Unprivileged users may call the service, since the GUI runs as one of
    them (issue #62), and only root may own the name."""
    bus_conf = (REPO_ROOT / "packaging" / "dbus" / "org.astrapi.LinuxSetup1.conf").read_text(encoding="utf-8")
    assert 'context="default"' in bus_conf, "users must be able to call the service"
    default_block = bus_conf.split('context="default"', 1)[1]
    assert 'allow own=' not in default_block, "default policy must not allow owning the name"
    assert 'send_destination="org.astrapi.LinuxSetup1"' in default_block