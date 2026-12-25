"""Issue #10 / D5: the backend's services do not import the unused shlex.

The same test once asserted that pwd is not imported either. That pinned a
defect: _report_path needs pwd to find the invoking user's home under sudo
(tests/python/test_fix_action_backend.py covers it). The services were
backend/linux_setup_backend.py before issue #146.
"""

import importlib


def test_backend_does_not_import_unused_shlex():
    backend = importlib.import_module("backend.services")
    assert not hasattr(backend, "shlex")
