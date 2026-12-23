"""Issue #10 / D5: linux_setup_backend.py does not import the unused shlex.

The same test once asserted that pwd is not imported either. That pinned a
defect: _report_path needs pwd to find the invoking user's home under sudo
(tests/python/test_fix_action_backend.py covers it).
"""

import importlib


def test_backend_does_not_import_unused_shlex():
    backend = importlib.import_module("backend.linux_setup_backend")
    assert not hasattr(backend, "shlex")
