"""Fix test for issue #10 / D5: linux_setup_backend.py no longer imports unused shlex and pwd.

RL-002 commit 2: flips the pin assertion — shlex and pwd are removed from
the imports. GREEN after the fix commit.
"""

import importlib
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))


def test_backend_no_longer_imports_unused_shlex_pwd():
    """Fixed: linux_setup_backend no longer imports shlex and pwd."""
    backend = importlib.import_module("linux_setup_backend")
    assert not hasattr(backend, "shlex")
    assert not hasattr(backend, "pwd")