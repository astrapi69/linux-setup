"""The restore target of each backup, as the GUI gets it (decision E5).

list_backups (the daemon's ListBackups) runs rollback.sh --list and returns
its lines as "backups". LS_BACKUP_DIR moves the backup directory.

PIN: these tests hold today's document: "backups" and "ok" only, and, when
the backup directory does not exist, the script's message as a backup.
"""

import os

from backend import services as backend


def _backup_dir(tmp_path, monkeypatch, names):
    backups = tmp_path / "backups"
    backups.mkdir()
    for name in names:
        (backups / name).write_text("x\n", encoding="utf-8")
    monkeypatch.setenv("LS_BACKUP_DIR", str(backups))
    return backups


def test_pin_the_listing_names_the_backups_and_nothing_else(tmp_path, monkeypatch):
    _backup_dir(tmp_path, monkeypatch, ["sshd_config_2026-01-01_000000", "stray"])
    result = backend.list_backups()
    assert result == {"backups": ["sshd_config_2026-01-01_000000", "stray"], "ok": True}


def test_pin_without_a_backup_directory_the_listing_holds_the_message(tmp_path, monkeypatch):
    missing = tmp_path / "missing"
    monkeypatch.setenv("LS_BACKUP_DIR", str(missing))
    result = backend.list_backups()
    assert result == {"backups": [f"No backups yet ({missing} does not exist)."], "ok": True}
    assert not os.path.exists(missing)
