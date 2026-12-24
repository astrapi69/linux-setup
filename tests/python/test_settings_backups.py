"""A change of a system setting and the files it rewrites (decision E5).

apply_system_setting, which the daemon's SetSettings runs as root, rewrites
one file per setting: updates.auto the apt periodic file, mail.recipient
security.env, timer.schedule the timer override (written for the weekly
schedule, removed for the daily one). The path seams LS_APT_PERIODIC_FILE,
LS_SECURITY_ENV and LS_TIMER_OVERRIDE_DIR put the files below a stand-in
for / (LS_RESTORE_ROOT), LS_BACKUP_DIR moves the backup directory, and a
systemctl on PATH records its calls.

PIN: these tests hold today's behaviour: no backup, a rewrite in place.
"""

import os
import subprocess
from pathlib import Path

import pytest

from backend import services as backend

AUTO = "/etc/apt/apt.conf.d/20auto-upgrades"
SECURITY_ENV = "/etc/linux-setup/security.env"
OVERRIDE = "/etc/systemd/system/security-check.timer.d/override.conf"
WEEKLY = "[Timer]\nOnCalendar=\nOnCalendar=Sun *-*-* 03:00:00\n"

# setting -> (value, listed file, content before the change)
CHANGES = {
    "updates.auto": (False, AUTO,
                     'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n'),
    "mail.recipient": ("new@example.org", SECURITY_ENV,
                       '# own line\nCHKROOTKIT_MAIL_TO="old@example.org"\n'),
    "timer.schedule": ("weekly-sun-03:00", OVERRIDE,
                       "[Timer]\nOnCalendar=\nOnCalendar=Mon *-*-* 01:00:00\n"),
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


@pytest.mark.parametrize("key", list(CHANGES))
def test_pin_a_setting_rewrites_its_file_without_a_backup(system, key):
    value, listed, before = CHANGES[key]
    path = _plant(system, listed, before)
    backend.apply_system_setting(key, value)
    assert path.read_text(encoding="utf-8") != before
    assert _backups(system) == []


@pytest.mark.parametrize("key", list(CHANGES))
def test_pin_a_setting_rewrites_its_file_in_place(system, key):
    value, listed, before = CHANGES[key]
    path = _plant(system, listed, before)
    inode = path.stat().st_ino
    backend.apply_system_setting(key, value)
    assert path.stat().st_ino == inode


def test_pin_the_daily_schedule_removes_the_override_without_a_backup(system):
    path = _plant(system, OVERRIDE, WEEKLY)
    backend.apply_system_setting("timer.schedule", "daily-07:00")
    assert not path.exists()
    assert _backups(system) == []


@pytest.mark.parametrize("key", list(CHANGES))
def test_a_setting_keeps_the_mode_of_the_file_it_rewrites(system, key):
    value, listed, before = CHANGES[key]
    path = _plant(system, listed, before, mode=0o640)
    backend.apply_system_setting(key, value)
    assert path.stat().st_mode & 0o7777 == 0o640


@pytest.mark.parametrize("listed", [SECURITY_ENV, OVERRIDE])
def test_pin_rollback_does_not_restore_security_env_or_the_timer_override(system, listed):
    path = _plant(system, listed, "current\n")
    system["backups"].mkdir()
    name = f"{Path(listed).name}_2026-01-01_000000"
    (system["backups"] / name).write_text("from-backup\n", encoding="utf-8")
    result = backend.restore_backup(name, str(path))
    assert result["returncode"] == 2
    assert result["output"].startswith(
        "Restore refused: the target is not one of the files linux-setup backs up")
    assert path.read_text(encoding="utf-8") == "current\n"
