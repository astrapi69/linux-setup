"""What the Backups dialog says when there is no backup yet.

harden copies a file to /var/backups/linux-setup/ before it changes it, and
so do the fixes whose catalog entry has "backup": True
(backend/core/fixes.py), the installers that call a backup function of
scripts/common.sh and a change of a System setting that rewrites a file
(backend/services.py, setting_file). The text comes from
gui/backup_texts.py: the fixes from the catalog, the installers and the
System settings from lists this file binds to the scripts, to
setting_file and to the labels of gui/settings_dialog.py.
"""

import ast
import re
from pathlib import Path

from backend.core.fixes import FIXES

REPO_ROOT = Path(__file__).resolve().parents[2]
# A call of a backup function of scripts/common.sh: backup_config,
# backup_config_if_changed, backup_config_ufw_files,
# backup_drop_unchanged_ufw_files and the like.
BACKUP_CALL = re.compile(r"\bbackup_(?:config|drop)\w*")


def _choose_backup():
    path = REPO_ROOT / "gui" / "main_window.py"
    text = path.read_text(encoding="utf-8")
    tree = ast.parse(text)
    (node,) = [n for n in ast.walk(tree)
               if isinstance(n, ast.FunctionDef) and n.name == "_choose_backup"]
    return node, ast.get_source_segment(text, node)


def _installers_that_back_up():
    scripts = sorted((REPO_ROOT / "scripts").glob("install-*.sh"))
    # The search below finds nothing in an empty list.
    assert len(scripts) > 10
    return [p.name for p in scripts if BACKUP_CALL.search(p.read_text(encoding="utf-8"))]


def _system_settings_that_back_up():
    """The System settings whose change rewrites a file: backend/services.py
    backs that file up first (setting_file, _back_up)."""
    from backend import services
    from backend.core.settings_schema import SYSTEM_SCHEMA

    return [key for key in SYSTEM_SCHEMA if services.setting_file(key)]


def test_the_installers_named_are_those_that_back_up():
    from gui import backup_texts

    assert list(backup_texts.INSTALLERS) == _installers_that_back_up()
    assert {"install-auditd.sh", "install-ufw.sh", "install-firewall.sh"} <= set(backup_texts.INSTALLERS)


def test_the_text_names_harden_each_fix_that_backs_up_and_each_installer():
    from gui import backup_texts

    lines = backup_texts.empty_backups_text().splitlines()
    assert lines[0] == "No config backups yet."
    assert any(line.startswith("- harden") for line in lines)
    for fix_id, entry in FIXES.items():
        assert (f"- the fix {fix_id}" in lines) == bool(entry["backup"]), fix_id
    assert {"ssh.password_auth_enabled", "firewall.disabled"} <= set(backup_texts.fixes_with_backup())
    for name in backup_texts.INSTALLERS:
        assert f"- {name}" in lines
    assert "/var/backups/linux-setup/" in backup_texts.empty_backups_text()


def test_a_fix_that_starts_to_back_up_is_named_without_an_edit(monkeypatch):
    from gui import backup_texts

    monkeypatch.setitem(FIXES, "example.new_fix", {"description": "", "backup": True})
    assert "- the fix example.new_fix" in backup_texts.empty_backups_text().splitlines()


def _settings_dialog_strings():
    """Every string constant of gui/settings_dialog.py, the labels among them."""
    tree = ast.parse((REPO_ROOT / "gui" / "settings_dialog.py").read_text(encoding="utf-8"))
    return {n.value for n in ast.walk(tree) if isinstance(n, ast.Constant) and isinstance(n.value, str)}


def test_the_text_names_each_system_setting_that_backs_up():
    # A change of one of these System settings backs up the file it
    # rewrites, so the text names it, with its label on the System tab.
    from gui import backup_texts

    keys = _system_settings_that_back_up()
    assert keys == ["updates.auto", "timer.schedule", "mail.recipient"]
    assert [key for key, _ in backup_texts.SYSTEM_SETTINGS] == keys
    labels = _settings_dialog_strings()
    lines = backup_texts.empty_backups_text().splitlines()
    for key, label in backup_texts.SYSTEM_SETTINGS:
        assert label in labels, key
        assert f"- the System setting {label}" in lines, key


def test_the_window_shows_the_text_of_the_logic_module():
    node, source = _choose_backup()
    calls = [n for n in ast.walk(node) if isinstance(n, ast.Call)
             and isinstance(n.func, ast.Attribute) and n.func.attr == "empty_backups_text"
             and isinstance(n.func.value, ast.Name) and n.func.value.id == "backup_texts"]
    assert len(calls) == 1
    # No list of its own beside it.
    assert "The SSH fix does the same" not in source
