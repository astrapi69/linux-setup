"""Every user setting has an effect (issue #88, roadmap goal 4, honest docs).

The Settings dialog shows each key of the user schema and the wiki says
what it does. A key that nothing reads tells the user something that is
not true. A key counts as read when a module of backend/ or gui/, other
than the schema itself and the settings dialog, holds the key as a string
constant of its own: a text that only names it, such as a docstring, does
not count.
"""

import ast
from pathlib import Path

from backend.core.settings_schema import USER_SCHEMA

REPO_ROOT = Path(__file__).resolve().parents[2]

# The schema names every key and the dialog loads and saves every key;
# neither gives a setting its effect.
NOT_READERS = {"backend/core/settings_schema.py", "gui/settings_dialog.py"}

# PIN: these settings are in the schema, the dialog and the wiki, and
# nothing reads them (issue #88). consent.preview_readonly left the set
# when gui/consent_logic.py began to read it, report.auto_open and
# notifications.enabled when gui/run_end_logic.py did.
UNREAD_TODAY = {
    "gui.refresh_interval_sec",
}


def _string_constants(source, filename="<source>"):
    tree = ast.parse(source, filename=filename)
    return {n.value for n in ast.walk(tree)
            if isinstance(n, ast.Constant) and isinstance(n.value, str)}


def _readers(key):
    """The modules of backend/ and gui/ that read the key."""
    found = []
    for package in ("backend", "gui"):
        for path in sorted((REPO_ROOT / package).rglob("*.py")):
            rel = path.relative_to(REPO_ROOT).as_posix()
            if rel in NOT_READERS:
                continue
            if key in _string_constants(path.read_text(encoding="utf-8"), rel):
                found.append(rel)
    return found


def test_every_user_setting_is_read_outside_the_schema_and_the_dialog():
    unread = {key for key in USER_SCHEMA if not _readers(key)}
    assert unread == UNREAD_TODAY


def test_the_checker_counts_a_constant_and_not_a_text_that_names_the_key():
    assert "report.auto_open" in _string_constants('KEY = "report.auto_open"\n')
    assert "report.auto_open" in _string_constants('store.get("report.auto_open")\n')
    assert "report.auto_open" not in _string_constants('"""Reads report.auto_open."""\n')
    assert "report.auto_open" not in _string_constants('# report.auto_open\nX = 1\n')
