"""Tests for issue #88 part 3: GUI settings dialog.

Qt-free logic lives in gui/settings_logic.py (testable in CI); the dialog
wiring is pinned via source assertions (PySide6 is not installed in CI).
"""

import ast
from pathlib import Path

from dbus_next.errors import DBusError

from gui import settings_logic

REPO_ROOT = Path(__file__).resolve().parents[2]

# The System tab's values as the dialog collects them.
COLLECTED = {
    "updates.auto": False,
    "timer.schedule": "daily-07:00",
    "mail.recipient": "",
    "process.allowlist": [],
    "listeners.expected": [],
}


def _function_source(path, name):
    src = path.read_text(encoding="utf-8")
    for node in ast.walk(ast.parse(src)):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name == name:
            return ast.get_source_segment(src, node)
    raise AssertionError(f"{name} not found in {path.name}")


def test_changed_keys_returns_only_differences():
    old = {"a": 1, "b": "x", "c": True}
    new = {"a": 1, "b": "y", "c": False}
    changes = settings_logic.changed_keys(old, new)
    assert changes == [("b", "x", "y"), ("c", True, False)]


def test_changed_keys_returns_no_change_while_the_current_values_are_unknown():
    assert settings_logic.changed_keys(None, COLLECTED) == []
    loaded = {**COLLECTED, "updates.auto": True}
    assert settings_logic.changed_keys(loaded, COLLECTED) == [("updates.auto", True, False)]


def test_a_failed_load_says_why_and_that_nothing_is_shown_or_saved():
    # A refused authentication arrives at the dialog as the daemon's D-Bus
    # error; GetSettings asks for the read action.
    error = DBusError("org.freedesktop.DBus.Error.AccessDenied",
                      "not authorized for org.astrapi.linux-setup.read")
    text = settings_logic.system_load_failed(error)
    assert "could not be loaded" in text
    assert "not authorized for org.astrapi.linux-setup.read" in text
    assert "No values are shown" in text
    assert "nothing on this tab is saved" in text
    assert "authentication" in settings_logic.SYSTEM_LOADING


def test_settings_dialog_shows_no_system_values_it_did_not_load():
    # Qt code, not importable in CI: the wiring is checked in the source.
    dialog = REPO_ROOT / "gui" / "settings_dialog.py"
    assert "SYSTEM_DEFAULTS" not in dialog.read_text(encoding="utf-8")
    assert "self.system_values = None" in _function_source(dialog, "__init__")
    load = _function_source(dialog, "_load_system")
    assert "settings_logic.system_load_failed" in load
    assert load.index("system_load_failed") < load.index("self.system_values = values")
    assert "setEnabled(False)" in _function_source(dialog, "_build_system_tab")


def test_the_mail_recipient_field_says_that_it_sends_no_mail_by_itself():
    # The facts behind the hint are bound in test_mail_recipient_texts.py.
    hint = settings_logic.MAIL_RECIPIENT_HINT
    assert hint.startswith("No mail unless")
    assert "etc/cron.daily/chkrootkit.sh" in hint
    assert "by hand" in hint
    dialog = REPO_ROOT / "gui" / "settings_dialog.py"
    build = _function_source(dialog, "_build_system_tab")
    assert "self.w_mail.setPlaceholderText(settings_logic.MAIL_RECIPIENT_HINT)" in build
    page = (REPO_ROOT / "docs" / "wiki" / "GUI-Dashboard-(Qt).md").read_text(encoding="utf-8")
    assert f'"{hint}"' in " ".join(page.split())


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
