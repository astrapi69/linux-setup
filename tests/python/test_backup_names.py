"""Which file a backup was taken of, read from its name: one rule, stated
once per language (is_backup_of in scripts/common.sh and in
backend/validation/names.py).

backup_config names a backup <file name>_<YYYY-MM-DD>_<HHMMSS>; the second
and later backup of one file in the same second gets "." and a number from
1 on after the stamp. rollback.sh restores a backup only onto the file
whose name the rule binds it to. The tests compare the two statements of
the rule on the same names, and check that every name backup_config gives
is one both take.
"""

import os
import subprocess
from pathlib import Path

import pytest

from backend.validation import names

REPO_ROOT = Path(__file__).resolve().parents[2]
COMMON = REPO_ROOT / "scripts" / "common.sh"

SSHD = "/etc/ssh/sshd_config"
AUTO = "/etc/apt/apt.conf.d/20auto-upgrades"
UFW = "/etc/default/ufw"

# (backup name, file) pairs whose backup was taken of that file.
TAKEN = [
    ("sshd_config_2026-01-01_070000", SSHD),
    ("sshd_config_2026-01-01_070000.1", SSHD),
    ("sshd_config_2026-01-01_070000.2", SSHD),
    ("sshd_config_2026-01-01_070000.10", SSHD),
    ("20auto-upgrades_2026-12-24_235959.9", AUTO),
    ("ufw_2026-01-01_000000", UFW),
    ("ufw_9999-99-99_999999", UFW),
]

# (backup name, file) pairs that do not belong together.
NOT_TAKEN = {
    "the number 0": ("sshd_config_2026-01-01_070000.0", SSHD),
    "a leading zero": ("sshd_config_2026-01-01_070000.01", SSHD),
    "a dot without a number": ("sshd_config_2026-01-01_070000.", SSHD),
    "a number and a letter": ("sshd_config_2026-01-01_070000.1a", SSHD),
    "two numbers": ("sshd_config_2026-01-01_070000.1.2", SSHD),
    "a negative number": ("sshd_config_2026-01-01_070000.-1", SSHD),
    "the number after an underscore": ("sshd_config_2026-01-01_070000_1", SSHD),
    "another ending": ("sshd_config_2026-01-01_070000.bak", SSHD),
    "a short time": ("sshd_config_2026-01-01_07000", SSHD),
    "a short month": ("sshd_config_2026-1-01_070000", SSHD),
    "no stamp": ("sshd_config_", SSHD),
    "the file name alone": ("sshd_config", SSHD),
    "a line break at the end": ("sshd_config_2026-01-01_070000\n", SSHD),
    "a line break before the number": ("sshd_config_2026-01-01_070000\n.1", SSHD),
    "a space in front": (" sshd_config_2026-01-01_070000", SSHD),
    "digits of another script": ("sshd_config_\uff12\uff10\uff12\uff16-01-01_070000", SSHD),
    "the backup of another file": ("ufw.conf_2026-01-01_000000", UFW),
    "a file whose name only begins like it": ("sshd_config_2026-01-01_070000",
                                               "/etc/ssh/sshd_config.d/00-linux-setup.conf"),
    "a file name that ends in a slash": ("_2026-01-01_000000", "/etc/ssh/"),
    "an empty name": ("", SSHD),
}


def _shell_is_backup_of(name, path):
    proc = subprocess.run(
        ["bash", "-c", 'source "$1" && is_backup_of "$2" "$3"', "_", str(COMMON), name, path],
        capture_output=True, text=True,
    )
    assert proc.returncode in (0, 1), proc.stderr
    return proc.returncode == 0


@pytest.mark.parametrize("name, path", TAKEN)
def test_a_backup_name_is_bound_to_the_file_it_was_taken_of(name, path):
    assert names.is_backup_of(name, path)


@pytest.mark.parametrize("case", list(NOT_TAKEN))
def test_any_other_name_is_bound_to_no_file(case):
    assert not names.is_backup_of(*NOT_TAKEN[case])


@pytest.mark.parametrize("value", [None, 1, b"sshd_config_2026-01-01_070000"])
def test_is_backup_of_takes_only_text(value):
    assert not names.is_backup_of(value, SSHD)
    assert not names.is_backup_of("sshd_config_2026-01-01_070000", value)


@pytest.mark.parametrize("name, path", [*TAKEN, *NOT_TAKEN.values()])
def test_the_shell_rule_agrees_with_the_python_rule(name, path):
    assert _shell_is_backup_of(name, path) == names.is_backup_of(name, path)


def test_every_name_backup_config_gives_is_bound_to_its_file(tmp_path):
    # Four backups of one file: three in one second (a date that gives
    # every call the same second), one with the real clock.
    stub = tmp_path / "bin"
    stub.mkdir()
    (stub / "date").write_text("#!/usr/bin/env bash\necho 2026-01-01_000000\n", encoding="utf-8")
    (stub / "date").chmod(0o755)
    src = tmp_path / "etc" / "sshd_config"
    src.parent.mkdir()
    src.write_text("x\n", encoding="utf-8")
    backups = tmp_path / "backups"

    def backup(path_env):
        env = dict(os.environ, LS_BACKUP_DIR=str(backups), PATH=path_env)
        proc = subprocess.run(
            ["bash", "-c", 'source "$1" && backup_config "$2"', "_", str(COMMON), str(src)],
            capture_output=True, text=True, env=env, check=True,
        )
        return Path(proc.stdout.strip()).name

    made = [backup(f"{stub}:{os.environ['PATH']}") for _ in range(3)]
    made.append(backup(os.environ["PATH"]))
    assert made[:3] == ["sshd_config_2026-01-01_000000",
                        "sshd_config_2026-01-01_000000.1",
                        "sshd_config_2026-01-01_000000.2"]
    assert sorted(os.listdir(backups)) == sorted(made)
    for name in made:
        assert names.is_backup_of(name, str(src))
        assert names.is_backup_of(name, SSHD)
        assert _shell_is_backup_of(name, SSHD)
        assert names.is_backup_name(name)
