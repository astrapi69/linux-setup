"""Fix test for issue #6: D-Bus daemon implements Fix.

RL-002 commit 2: flips the pin assertion — Fix is now implemented on
LinuxSetupService and delegates to run_provision("fix", profile=fix_id).
GREEN after the fix commit.
"""

from backend import linux_setupd


def test_daemon_implements_fix_method():
    """Fixed: Fix is declared in the XML contract and implemented."""
    implemented = {
        name
        for name in vars(linux_setupd.LinuxSetupService)
        if not name.startswith("_")
    }
    assert "Fix" in implemented, "Fix should be implemented"