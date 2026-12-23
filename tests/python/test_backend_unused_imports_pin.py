"""Issue #10 / D5: linux_setup_backend.py does not import the unused shlex.

The same test once asserted that pwd is not imported either. That pinned a
defect: _report_path needs pwd to find the invoking user's home under sudo
(tests/python/test_fix_action_backend.py covers it).
"""

import importlib
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))


def test_backend_does_not_import_unused_shlex():
    backend = importlib.import_module("linux_setup_backend")
    assert not hasattr(backend, "shlex")
