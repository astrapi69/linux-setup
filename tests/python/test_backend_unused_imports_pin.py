"""Pin test for issue #10 / D5: linux_setup_backend.py imports unused shlex and pwd.

RL-002 commit 1: pins today's (defective) behaviour — the module imports
shlex and pwd but never uses them. The test asserts they are present in
the module namespace; GREEN on today's code (that is the pin). The fix
commit removes the imports and flips the assertion.
"""

import importlib
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))


def test_pin_backend_imports_unused_shlex_pwd():
    """Today: linux_setup_backend imports shlex and pwd (unused)."""
    backend = importlib.import_module("linux_setup_backend")
    # PIN: unused imports are still present in the namespace.
    assert hasattr(backend, "shlex")
    assert hasattr(backend, "pwd")