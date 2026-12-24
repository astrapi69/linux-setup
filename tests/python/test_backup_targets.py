"""The restore target of each backup, as the GUI gets it (decision E5).

list_backups (the daemon's ListBackups) runs rollback.sh --list and returns
its backup names as "backups" and, as "targets", for each backup of a file
that rollback.sh restores, that file, taken from BACKED_UP_FILES in
scripts/common.sh. The GUI's Qt-free part (gui/backups_logic.py) restores a
backup onto that target and says why it restores a backup without one. No
list of the files is kept in Python. LS_BACKUP_DIR moves the backup
directory.
"""

import importlib
import subprocess
from pathlib import Path

import pytest

from backend import services as backend
from backend.validation import names

REPO_ROOT = Path(__file__).resolve().parents[2]


@pytest.fixture
def backups_logic():
    # Imported for each test that needs it: without the module those tests
    # fail, and the rest of the suite still runs.
    return importlib.import_module("gui.backups_logic")


def _listed():
    proc = subprocess.run(
        ["bash", "-c", 'source "$1" && printf "%s\\n" "${BACKED_UP_FILES[@]}"', "_",
         str(REPO_ROOT / "scripts" / "common.sh")],
        capture_output=True, text=True, check=True,
    )
    return [line for line in proc.stdout.splitlines() if line]


def _backup_dir(tmp_path, monkeypatch, backup_names):
    backups = tmp_path / "backups"
    backups.mkdir()
    for name in backup_names:
        (backups / name).write_text("x\n", encoding="utf-8")
    monkeypatch.setenv("LS_BACKUP_DIR", str(backups))
    return backups


# --- the daemon's document -----------------------------------------------------


def test_the_listing_names_the_file_each_backup_is_restored_onto(tmp_path, monkeypatch):
    listed = _listed()
    expected = {}
    for path in listed:
        file_name = Path(path).name
        for stamp in ("2026-01-01_000000", "2026-01-01_000000.1"):
            expected[f"{file_name}_{stamp}"] = path
    others = ["stray", "sshd_config_2026-01-01_000000.bak", "sshd_config"]
    _backup_dir(tmp_path, monkeypatch, [*expected, *others])
    result = backend.list_backups()
    assert result["ok"] is True
    assert sorted(result["backups"]) == sorted([*expected, *others])
    assert result["targets"] == expected
    # Every listed file has a backup the GUI can restore.
    assert set(result["targets"].values()) == set(listed)


def test_without_a_backup_directory_the_listing_is_empty(tmp_path, monkeypatch):
    monkeypatch.setenv("LS_BACKUP_DIR", str(tmp_path / "missing"))
    assert backend.list_backups() == {"backups": [], "ok": True, "targets": {}}


def test_backup_targets_binds_each_backup_to_at_most_one_file():
    files = ["/etc/ssh/sshd_config", "/etc/ufw/ufw.conf", "/etc/default/ufw"]
    backups = ["sshd_config_2026-01-01_000000", "ufw_2026-01-01_000000.2",
               "ufw.conf_2026-01-01_000000", "ufw.conf_2026-01-01_000000.0", "other"]
    assert names.backup_targets(backups, files) == {
        "sshd_config_2026-01-01_000000": "/etc/ssh/sshd_config",
        "ufw_2026-01-01_000000.2": "/etc/default/ufw",
        "ufw.conf_2026-01-01_000000": "/etc/ufw/ufw.conf",
    }


# --- the GUI's Qt-free part ------------------------------------------------------

LISTING = {
    "backups": ["sshd_config_2026-01-01_000000", "stray"],
    "ok": True,
    "targets": {"sshd_config_2026-01-01_000000": "/etc/ssh/sshd_config"},
}


def test_the_chooser_shows_each_backup_with_its_full_path(backups_logic):
    entries = backups_logic.items(LISTING)
    assert entries == ["/var/backups/linux-setup/sshd_config_2026-01-01_000000",
                       "/var/backups/linux-setup/stray"]
    assert [backups_logic.name_of(e) for e in entries] == LISTING["backups"]


def test_a_backup_is_restored_onto_the_target_the_listing_gives(backups_logic):
    assert backups_logic.target_of(LISTING, "sshd_config_2026-01-01_000000") == "/etc/ssh/sshd_config"


def test_a_backup_without_a_target_is_not_restored_and_the_gui_says_why(backups_logic):
    assert backups_logic.target_of(LISTING, "stray") is None
    text = backups_logic.no_target_text(LISTING, "stray")
    assert text.startswith("stray is not a backup of a file linux-setup restores")


@pytest.mark.parametrize("targets", [None, "x", ["/etc/ssh/sshd_config"]])
def test_a_listing_without_targets_restores_nothing_and_names_the_older_daemon(backups_logic, targets):
    listing = {"backups": ["sshd_config_2026-01-01_000000"], "ok": True}
    if targets is not None:
        listing["targets"] = targets
    assert backups_logic.target_of(listing, "sshd_config_2026-01-01_000000") is None
    assert "older than this GUI" in backups_logic.no_target_text(listing, "sshd_config_2026-01-01_000000")


@pytest.mark.parametrize("target", [None, "", 1, ["/etc/ssh/sshd_config"]])
def test_a_target_that_is_not_a_path_is_none(backups_logic, target):
    listing = {"backups": ["b"], "targets": {"b": target}}
    assert backups_logic.target_of(listing, "b") is None
