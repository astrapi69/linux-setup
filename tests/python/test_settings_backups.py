"""A change of a system setting and the files it rewrites (decision E5).

apply_system_setting, which the daemon's SetSettings runs as root, rewrites
one file per setting: updates.auto the apt periodic file, mail.recipient
security.env, timer.schedule the timer override (written for the weekly
schedule, removed for the daily one). Before it changes one that exists,
it backs it up by the scripts' own rule (backup_config_if_changed and
backup_config in scripts/common.sh), then puts the new content in place
whole, with the owner and mode the file had. rollback.sh restores each
such backup onto its file.

The path seams LS_APT_PERIODIC_FILE, LS_SECURITY_ENV and
LS_TIMER_OVERRIDE_DIR put the files below a stand-in for / (LS_RESTORE_ROOT),
LS_BACKUP_DIR moves the backup directory, and the programs a restore runs
are stubs on PATH that record their calls.
"""

import os
import subprocess
from pathlib import Path

import pytest

from backend import services as backend
from backend.validation import names

REPO_ROOT = Path(__file__).resolve().parents[2]
AUTO = "/etc/apt/apt.conf.d/20auto-upgrades"
SECURITY_ENV = "/etc/linux-setup/security.env"
OVERRIDE = "/etc/systemd/system/security-check.timer.d/override.conf"
WEEKLY = "[Timer]\nOnCalendar=\nOnCalendar=Sun *-*-* 03:00:00\n"

# setting -> (value, listed file, content before the change, content after)
CHANGES = {
    "updates.auto": (False, AUTO,
                     'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n',
                     'APT::Periodic::Update-Package-Lists "0";\nAPT::Periodic::Unattended-Upgrade "0";\n'),
    "mail.recipient": ("new@example.org", SECURITY_ENV,
                       '# own line\nCHKROOTKIT_MAIL_TO="old@example.org"\n',
                       '# own line\nCHKROOTKIT_MAIL_TO="new@example.org"\n'),
    "timer.schedule": ("weekly-sun-03:00", OVERRIDE,
                       "[Timer]\nOnCalendar=\nOnCalendar=Mon *-*-* 01:00:00\n",
                       WEEKLY),
}

# What a restore of the listed file runs after the copy.
APPLIED = {
    AUTO: [],
    SECURITY_ENV: [],
    OVERRIDE: ["systemctl daemon-reload", "systemctl try-restart security-check.timer"],
}


@pytest.fixture
def system(tmp_path, monkeypatch):
    root = tmp_path / "root"
    backups = tmp_path / "backups"
    stub = tmp_path / "bin"
    stub.mkdir()
    calls = tmp_path / "calls.log"
    calls.write_text("", encoding="utf-8")
    for cmd in ("systemctl", "sshd", "sysctl", "fail2ban-client", "augenrules"):
        (stub / cmd).write_text(
            f'#!/usr/bin/env bash\necho "{cmd} $*" >> "{calls}"\nexit 0\n', encoding="utf-8")
        (stub / cmd).chmod(0o755)
    monkeypatch.setenv("PATH", f"{stub}:{os.environ['PATH']}")
    monkeypatch.setenv("LS_RESTORE_ROOT", str(root))
    monkeypatch.setenv("LS_BACKUP_DIR", str(backups))
    monkeypatch.setenv("LS_APT_PERIODIC_FILE", str(root) + AUTO)
    monkeypatch.setenv("LS_SECURITY_ENV", str(root) + SECURITY_ENV)
    monkeypatch.setenv("LS_TIMER_OVERRIDE_DIR", str(root) + str(Path(OVERRIDE).parent))
    return {"root": root, "backups": backups, "calls": calls}


def _file(system, listed):
    return Path(str(system["root"]) + listed)


def _plant(system, listed, text, mode=0o644):
    path = _file(system, listed)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    path.chmod(mode)
    return path


def _backups(system):
    if not system["backups"].exists():
        return []
    return sorted(os.listdir(system["backups"]))


def _calls(system):
    return system["calls"].read_text(encoding="utf-8").splitlines()


@pytest.mark.parametrize("key", list(CHANGES))
def test_a_setting_backs_up_the_file_it_changes_once(system, key):
    value, listed, before, after = CHANGES[key]
    path = _plant(system, listed, before)
    backend.apply_system_setting(key, value)
    assert path.read_text(encoding="utf-8") == after
    made = _backups(system)
    assert len(made) == 1
    assert names.is_backup_of(made[0], listed)
    assert (system["backups"] / made[0]).read_text(encoding="utf-8") == before
    # The same value again changes nothing: no second backup.
    backend.apply_system_setting(key, value)
    assert _backups(system) == made


@pytest.mark.parametrize("key", list(CHANGES))
def test_a_setting_takes_no_backup_of_a_file_that_already_has_the_content(system, key):
    value, listed, _, after = CHANGES[key]
    _plant(system, listed, after)
    backend.apply_system_setting(key, value)
    assert _backups(system) == []


@pytest.mark.parametrize("key", list(CHANGES))
def test_a_setting_takes_no_backup_when_the_file_does_not_exist(system, key):
    value, listed, _, after = CHANGES[key]
    old_umask = os.umask(0o022)
    try:
        backend.apply_system_setting(key, value)
    finally:
        os.umask(old_umask)
    path = _file(system, listed)
    if key == "mail.recipient":
        after = 'CHKROOTKIT_MAIL_TO="new@example.org"\n'
    assert path.read_text(encoding="utf-8") == after
    # Created as open() created it before: 0666 less the umask.
    assert path.stat().st_mode & 0o7777 == 0o644
    assert _backups(system) == []


@pytest.mark.parametrize("key", list(CHANGES))
def test_a_setting_replaces_its_file_whole(system, key):
    value, listed, before, _ = CHANGES[key]
    path = _plant(system, listed, before)
    inode = path.stat().st_ino
    backend.apply_system_setting(key, value)
    # A new file renamed over the old one (write_whole): a reader, such as
    # a root shell that sources security.env, finds the old content or the
    # new one, never a part. No temporary file is left beside it.
    assert path.stat().st_ino != inode
    assert os.listdir(path.parent) == [path.name]


@pytest.mark.parametrize("key", list(CHANGES))
def test_a_setting_keeps_the_mode_of_the_file_it_rewrites(system, key):
    value, listed, before, _ = CHANGES[key]
    path = _plant(system, listed, before, mode=0o640)
    backend.apply_system_setting(key, value)
    assert path.stat().st_mode & 0o7777 == 0o640


def test_the_daily_schedule_removes_the_override_after_a_backup(system):
    path = _plant(system, OVERRIDE, WEEKLY)
    backend.apply_system_setting("timer.schedule", "daily-07:00")
    assert not path.exists()
    made = _backups(system)
    assert len(made) == 1
    assert names.is_backup_of(made[0], OVERRIDE)
    assert (system["backups"] / made[0]).read_text(encoding="utf-8") == WEEKLY


def test_the_daily_schedule_without_an_override_takes_no_backup(system):
    backend.apply_system_setting("timer.schedule", "daily-07:00")
    assert not _file(system, OVERRIDE).exists()
    assert _backups(system) == []


@pytest.mark.parametrize("key", list(CHANGES))
def test_a_backup_that_cannot_be_taken_leaves_the_file_as_it_was(system, key, tmp_path, monkeypatch):
    value, listed, before, _ = CHANGES[key]
    path = _plant(system, listed, before)
    # The backup directory cannot be created: a file stands in its place.
    blocker = tmp_path / "not-a-directory"
    blocker.write_text("", encoding="utf-8")
    monkeypatch.setenv("LS_BACKUP_DIR", str(blocker / "backups"))
    with pytest.raises(OSError, match="no backup of .* could be taken"):
        backend.apply_system_setting(key, value)
    assert path.read_text(encoding="utf-8") == before
    assert os.listdir(path.parent) == [path.name]


@pytest.mark.parametrize("key", list(CHANGES))
def test_rollback_restores_what_a_setting_backed_up(system, key):
    value, listed, before, _ = CHANGES[key]
    path = _plant(system, listed, before)
    backend.apply_system_setting(key, value)
    [name] = _backups(system)
    system["calls"].write_text("", encoding="utf-8")
    result = backend.restore_backup(name, str(path))
    assert result["ok"] is True, result
    assert path.read_text(encoding="utf-8") == before
    assert _calls(system) == APPLIED[listed]


def test_rollback_puts_back_the_override_the_daily_schedule_removed(system):
    path = _plant(system, OVERRIDE, WEEKLY)
    backend.apply_system_setting("timer.schedule", "daily-07:00")
    [name] = _backups(system)
    system["calls"].write_text("", encoding="utf-8")
    result = backend.restore_backup(name, str(path))
    assert result["ok"] is True, result
    assert path.read_text(encoding="utf-8") == WEEKLY
    assert _calls(system) == APPLIED[OVERRIDE]


def _listed():
    proc = subprocess.run(
        ["bash", "-c", 'source "$1" && printf "%s\\n" "${BACKED_UP_FILES[@]}"', "_",
         str(REPO_ROOT / "scripts" / "common.sh")],
        capture_output=True, text=True, check=True,
    )
    return [line for line in proc.stdout.splitlines() if line]


def test_every_file_a_setting_rewrites_is_one_rollback_restores(monkeypatch):
    for seam in ("LS_APT_PERIODIC_FILE", "LS_SECURITY_ENV", "LS_TIMER_OVERRIDE_DIR"):
        monkeypatch.delenv(seam, raising=False)
    from backend.core.settings_schema import SYSTEM_SCHEMA

    rewritten = {backend.setting_file(key) for key in SYSTEM_SCHEMA} - {None}
    assert rewritten == {AUTO, SECURITY_ENV, OVERRIDE}
    assert rewritten <= set(_listed())
