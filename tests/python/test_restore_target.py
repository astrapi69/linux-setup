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

import ast
import json
import re
import subprocess
from pathlib import Path

import pytest

from backend import services as backend
from backend.storage import backups as backup_store
from backend.validation import names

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
    result = backup_store.read_backup(_read_case(tree, case))
    assert "error" in result
    assert "content" not in result
    assert "MARKER-CONTENT" not in json.dumps(result)


@pytest.mark.parametrize("name", [NAME, "sshd_config_2026-01-01_000000", "a-b.c_d",
                                  "20auto-upgrades_2026-01-01_000000.1"])
def test_is_backup_name_takes_a_name_as_list_prints_it(name):
    assert names.is_backup_name(name)


@pytest.mark.parametrize("name", ["", ".", "..", "-x", "a/b", "/abs", "../x", "a\0b", None])
def test_is_backup_name_refuses_everything_else(name):
    assert not names.is_backup_name(name)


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
    assert result["ok"] is False
    assert result["returncode"] == 2
    assert result["output"].startswith("Restore refused: ")
    assert result["output"].count("\n") == 1
    assert tree["target"].read_text(encoding="utf-8") == "current\n"
    assert tree["marker"].read_text(encoding="utf-8") == MARKER_TEXT


# --- the list of files a restore writes -----------------------------------

SCRIPTS = REPO_ROOT / "scripts"
# A call of backup_config or backup_config_if_changed and its first argument:
# a literal path or a quoted variable.
BACKUP_CALL = re.compile(r'\bbackup_config(?:_if_changed)?\s+("\$\{?\w+\}?"|[^\s")]+)')
# A call of backup_config_ufw_files, which backs up each of UFW_FILES
# (common.sh).
UFW_BACKUP_CALL = re.compile(r"\bbackup_config_ufw_files\b")


def _listed():
    proc = subprocess.run(
        ["bash", "-c", 'source "$1" && printf "%s\\n" "${BACKED_UP_FILES[@]}"', "_",
         str(SCRIPTS / "common.sh")],
        capture_output=True, text=True, check=True,
    )
    return [line for line in proc.stdout.splitlines() if line]


def _array(name, lines):
    """The entries of the array <name> as the last declaration in <lines>
    gives them: NAME=(a b) on one line, or NAME=( and ) on lines of their
    own with one absolute path on each line between. None when <lines> do
    not declare it, or not in one of these two forms."""
    for i in range(len(lines) - 1, -1, -1):
        one = re.match(rf"\s*{name}=\(([^)]*)\)\s*$", lines[i])
        if one:
            return one.group(1).split()
        if re.match(rf"\s*{name}=\(\s*$", lines[i]):
            entries = []
            for line in lines[i + 1:]:
                if re.match(r"\s*\)\s*$", line):
                    return entries
                entry = re.fullmatch(r"\s*(/\S+)\s*", line)
                if not entry:
                    return None
                entries.append(entry.group(1))
            return None
    return None


def _sources_common(lines):
    return any(re.match(r'\s*source\s+".*/common\.sh"\s*$', line) for line in lines)


def _resolve(lines, index, var):
    """The paths <var> holds at lines[index]: the default of the nearest
    VAR="${LS_...:-default}" above it, or the entries of the array the
    nearest `for VAR in "${ARRAY[@]}"` above it walks. The array is declared
    above the call in the same script, or in common.sh when the script
    sources it. None if neither."""
    for line in reversed(lines[:index]):
        m = re.match(rf'\s*{var}="\$\{{LS_\w+:-(/[^}}]+)\}}"\s*$', line)
        if m:
            return [m.group(1)]
        m = re.match(rf'\s*for {var} in "\$\{{(\w+)\[@\]\}}"', line)
        if m:
            entries = _array(m.group(1), lines[:index])
            if entries is None and _sources_common(lines):
                common = (SCRIPTS / "common.sh").read_text(encoding="utf-8").splitlines()
                entries = _array(m.group(1), common)
            return entries
    return None


def _backed_up_by_scripts():
    """Every path the scripts pass to backup_config or
    backup_config_if_changed or back up with backup_config_ufw_files, and
    the calls whose argument is not known."""
    paths, unknown = set(), []
    for script in sorted(SCRIPTS.glob("*.sh")):
        if script.name == "common.sh":  # the helpers themselves
            continue
        lines = script.read_text(encoding="utf-8").splitlines()
        for i, line in enumerate(lines):
            if line.lstrip().startswith("#"):
                continue
            if UFW_BACKUP_CALL.search(line):
                common = (SCRIPTS / "common.sh").read_text(encoding="utf-8").splitlines()
                ufw_files = _array("UFW_FILES", common)
                if ufw_files:
                    paths.update(ufw_files)
                else:
                    unknown.append(f"{script.name}:{i + 1}: {line.strip()}")
            for m in BACKUP_CALL.finditer(line):
                arg = m.group(1)
                if arg.startswith("/"):
                    paths.add(arg)
                    continue
                var = re.fullmatch(r'"\$\{?(\w+)\}?"', arg)
                resolved = _resolve(lines, i, var.group(1)) if var else None
                if resolved:
                    paths.update(resolved)
                else:
                    unknown.append(f"{script.name}:{i + 1}: {line.strip()}")
    return paths, unknown


def test_the_files_a_restore_writes_are_the_files_the_scripts_back_up():
    listed = _listed()
    by_scripts, unknown = _backed_up_by_scripts()
    assert unknown == []
    assert len(listed) == len(set(listed))
    assert set(listed) == by_scripts
    assert len(by_scripts) >= 13


def test_no_two_files_a_restore_writes_share_a_file_name():
    # A backup is named after its file's name alone; a shared name would
    # make a backup of one file a backup of the other.
    names = [Path(p).name for p in _listed()]
    assert names
    assert len(names) == len(set(names))


def _gui_functions():
    tree = ast.parse((REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8"))
    return {n.name: n for n in ast.walk(tree) if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef))}


def test_the_gui_restores_only_listed_files_each_from_its_own_backups():
    # The GUI holds no table of restore targets: the target of a backup is
    # the one the daemon's listing gives (backups_logic.target_of), which
    # list_backups takes from BACKED_UP_FILES (test_backup_targets.py).
    choose = _gui_functions()["_choose_backup"]
    assert not [n for n in ast.walk(choose) if isinstance(n, ast.Dict)]
    assert not [n for n in ast.walk(choose) if isinstance(n, ast.Constant)
                and isinstance(n.value, str) and n.value.startswith("/etc/")]
    calls = [n for n in ast.walk(choose) if isinstance(n, ast.Call)
             and isinstance(n.func, ast.Attribute) and n.func.attr == "target_of"
             and isinstance(n.func.value, ast.Name) and n.func.value.id == "backups_logic"]
    assert len(calls) == 1
    previews = [n for n in ast.walk(choose) if isinstance(n, ast.Call)
                and isinstance(n.func, ast.Attribute) and n.func.attr == "_preview_backup"]
    assert len(previews) == 1


def test_the_gui_passes_the_backup_by_its_name():
    restore = _gui_functions()["_restore_backup"]
    calls = [n for n in ast.walk(restore) if isinstance(n, ast.Call)
             and isinstance(n.func, ast.Attribute) and n.func.attr == "restore_backup"]
    assert len(calls) == 1
    first = calls[0].args[0]
    assert isinstance(first, ast.Name)
    assert first.id == restore.args.args[1].arg  # the parameter after self: the name
