"""Pin test for issue #6: D-Bus daemon does not implement Fix although the introspection contract declares it.

RL-002 commit 1: pins today's (defective) behaviour — LinuxSetupService
implements Version, Audit, Harden, GetLatest but not Fix, while the
introspection XML declares Fix. This test asserts the missing method and
is GREEN on today's code. The fix commit implements Fix and flips the
test. PoC of defect: run 50467513462 (test_b1).
"""

import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))

import linux_setupd  # noqa: E402


def test_pin_daemon_lacks_fix_method():
    """Today: Fix is declared in the XML contract but not implemented."""
    implemented = {
        name
        for name in vars(linux_setupd.LinuxSetupService)
        if not name.startswith("_")
    }
    # PIN: Fix is not implemented.
    assert "Fix" not in implemented, "Fix should not be implemented yet"