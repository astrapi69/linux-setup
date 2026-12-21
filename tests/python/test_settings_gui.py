"""Tests for issue #88 part 3: GUI settings dialog.

Qt-free logic lives in gui/settings_logic.py (testable in CI); the dialog
wiring is pinned via source assertions (PySide6 is not installed in CI).
"""

import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT))

from gui import settings_logic  # noqa: E402


def test_changed_keys_returns_only_differences():
    old = {"a": 1, "b": "x", "c": True}
    new = {"a": 1, "b": "y", "c": False}
    changes = settings_logic.changed_keys(old, new)
    assert changes == [("b", "x", "y"), ("c", True, False)]


def test_parse_allowlist_strips_comments_and_blanks():
    text = "# comment\n\n/opt/tool\n  my-server  \n"
    assert settings_logic.parse_allowlist(text) == ["/opt/tool", "my-server"]


def test_format_allowlist_roundtrips():
    entries = ["/opt/tool", "my-server"]
    assert settings_logic.parse_allowlist(settings_logic.format_allowlist(entries)) == entries


def test_gui_has_settings_button_and_dialog():
    src = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
    assert "Settings" in src
    assert "SettingsDialog" in src


def test_settings_dialog_asks_consent_before_system_changes():
    src = (REPO_ROOT / "gui" / "settings_dialog.py").read_text(encoding="utf-8")
    assert "set_settings" in src
    assert "QMessageBox" in src
    # consent dialog must come before the system-level write
    assert src.index("QMessageBox") < src.index("set_settings")
    assert "changed_keys" in src


def test_wiki_documents_the_settings_area():
    wiki = (REPO_ROOT / "docs" / "wiki" / "Configuration-&-Profiles.md").read_text(encoding="utf-8")
    assert "Settings" in wiki
    assert "settings.json" in wiki
