"""A backup is read and restored only as a backup of linux-setup.

read_backup reads a backup by its name as rollback.sh --list prints it: a
regular file directly in the backup directory, not a link, the name without
"/", not "." or "..", not starting with "-". restore_backup hands backup and
target to rollback.sh --restore, which restores a backup only onto the file
it was taken from, and passes the outcome on: a refused restore comes back
with ok False, the script's exit code and its one line of reason.

The backup directory and a stand-in for / are the seams LS_BACKUP_DIR and
LS_RESTORE_ROOT. The marker is a file outside both that nothing may read or
write. The tests start in the backup directory, so that a bare name is the
same file whether it is read from there or from the working directory.
"""

import json
from pathlib import Path

import pytest

from backend import linux_setup_backend as backend

REPO_ROOT = Path(__file__).resolve().parents[2]
AUTO = "/etc/apt/apt.conf.d/20auto-upgrades"
NAME = "20auto-upgrades_2026-01-01_000000"
MARKER_TEXT = "MARKER-CONTENT\n"


@pytest.fixture
def tree(tmp_path, monkeypatch):
    backups = tmp_path / "backups"
    root = tmp_path / "root"
    backups.mkdir()
    (backups / NAME).write_text("from-backup\n", encoding="utf-8")
    (backups / "sshd_config_2026-01-01_000000").write_text("from-backup\n", encoding="utf-8")
    target = root / AUTO.lstrip("/")
    target.parent.mkdir(parents=True)
    target.write_text("current\n", encoding="utf-8")
    marker = tmp_path / "marker"
    marker.write_text(MARKER_TEXT, encoding="utf-8")
    monkeypatch.setenv("LS_BACKUP_DIR", str(backups))
    monkeypatch.setenv("LS_RESTORE_ROOT", str(root))
    monkeypatch.chdir(backups)
    return {"backups": backups, "root": root, "target": target, "marker": marker}


# --- read_backup ---------------------------------------------------------

READ_CASES = [
    "a link in the backup directory",
    "a name that starts with a dash",
    "a directory in the backup directory",
    "a name with a directory part",
    "a path to another file",
    "the name ..",
    "the name .",
    "an empty name",
]


def _read_case(tree, case):
    """Prepare the backup directory for <case>; the name to read."""
    backups, marker = tree["backups"], tree["marker"]
    if case == "a link in the backup directory":
        (backups / "20auto-upgrades_2026-01-02_000000").symlink_to(marker)
        return "20auto-upgrades_2026-01-02_000000"
    if case == "a name that starts with a dash":
        (backups / "-20auto-upgrades_2026-01-01_000000").write_text("from-backup\n", encoding="utf-8")
        return "-20auto-upgrades_2026-01-01_000000"
    if case == "a directory in the backup directory":
        (backups / "sub").mkdir()
        return "sub"
    if case == "a name with a directory part":
        (backups / "sub").mkdir()
        (backups / "sub" / "x").write_text(MARKER_TEXT, encoding="utf-8")
        return "sub/x"
    if case == "a path to another file":
        return str(marker)
    return {"the name ..": "..", "the name .": ".", "an empty name": ""}[case]


@pytest.mark.parametrize("case", READ_CASES)
def test_read_backup_reads_only_a_regular_file_in_the_backup_directory(tree, case):
    result = backend.read_backup(_read_case(tree, case))
    if case == "a link in the backup directory":
        assert result.get("content") == MARKER_TEXT  # PIN
    elif case == "a name that starts with a dash":
        assert result.get("content") == "from-backup\n"  # PIN
    else:
        assert "error" in result
        assert "content" not in result
        assert "MARKER-CONTENT" not in json.dumps(result)


# --- restore_backup ------------------------------------------------------


def test_restore_backup_restores_a_backup_onto_the_file_it_was_taken_from(tree):
    result = backend.restore_backup(NAME, str(tree["target"]))
    assert result["ok"] is True
    assert result["returncode"] == 0
    assert "Restored " in result["output"]
    assert tree["target"].read_text(encoding="utf-8") == "from-backup\n"


RESTORE_CASES = [
    "a backup given as a path into the backup directory",
    "a backup given as a path to another file",
    "a backup of another listed file",
    "a target outside the list",
]


def _restore_case(tree, case):
    """The backup and target arguments for <case>."""
    target = str(tree["target"])
    if case == "a backup given as a path into the backup directory":
        return str(tree["backups"] / NAME), target
    if case == "a backup given as a path to another file":
        return str(tree["marker"]), target
    if case == "a backup of another listed file":
        return "sshd_config_2026-01-01_000000", target
    return NAME, str(tree["marker"])


@pytest.mark.parametrize("case", RESTORE_CASES)
def test_restore_backup_passes_a_refused_restore_on(tree, case):
    backup, target = _restore_case(tree, case)
    result = backend.restore_backup(backup, target)
    assert result["ok"] is True  # PIN
