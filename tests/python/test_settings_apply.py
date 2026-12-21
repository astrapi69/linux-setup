"""Tests for issue #109: apply_system_setting and SetSettings wiring."""

import json
import os
import sys
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))

import linux_setup_backend as backend  # noqa: E402
import linux_setupd  # noqa: E402
import settings  # noqa: E402


def test_updates_auto_writes_periodic_config(tmp_path, monkeypatch):
    target = tmp_path / "20auto-upgrades"
    monkeypatch.setenv("LS_APT_PERIODIC_FILE", str(target))
    backend.apply_system_setting("updates.auto", False)
    assert 'Unattended-Upgrade "0"' in target.read_text()
    backend.apply_system_setting("updates.auto", True)
    assert 'Unattended-Upgrade "1"' in target.read_text()


def test_mail_recipient_replaces_and_appends(tmp_path, monkeypatch):
    env_file = tmp_path / "security.env"
    env_file.write_text('EMAIL="x@y.z"\nCHKROOTKIT_MAIL_TO="old@x"\n')
    monkeypatch.setenv("LS_SECURITY_ENV", str(env_file))
    backend.apply_system_setting("mail.recipient", "new@x")
    content = env_file.read_text()
    assert 'CHKROOTKIT_MAIL_TO="new@x"' in content
    assert "old@x" not in content
    assert 'EMAIL="x@y.z"' in content
    env_file.write_text("")
    backend.apply_system_setting("mail.recipient", "a@b.c")
    assert 'CHKROOTKIT_MAIL_TO="a@b.c"' in env_file.read_text()


def test_timer_schedule_writes_and_removes_override(tmp_path, monkeypatch):
    override_dir = tmp_path / "security-check.timer.d"
    monkeypatch.setenv("LS_TIMER_OVERRIDE_DIR", str(override_dir))
    monkeypatch.setattr(backend.subprocess, "run", lambda *a, **k: None)
    backend.apply_system_setting("timer.schedule", "weekly-sun-03:00")
    override = override_dir / "override.conf"
    assert override.exists()
    assert "OnCalendar=Sun *-*-* 03:00:00" in override.read_text()
    backend.apply_system_setting("timer.schedule", "daily-07:00")
    assert not override.exists()


def test_allowlist_and_listeners_are_consumed_directly(tmp_path, monkeypatch):
    # no file side effects expected; must not raise
    backend.apply_system_setting("process.allowlist", ["/opt/tool"])
    backend.apply_system_setting("listeners.expected", ["myserver"])


def test_set_settings_applies_the_value(tmp_path, monkeypatch):
    store = settings.SettingsStore(tmp_path / "sys.json", settings.SYSTEM_SCHEMA)
    monkeypatch.setattr(settings, "system_store", lambda: store)
    applied = []
    monkeypatch.setattr(linux_setupd, "apply_system_setting", lambda k, v: applied.append((k, v)))

    async def allow(bus, action_id=None):
        return True

    import auth

    monkeypatch.setattr(auth, "require_authorization", allow)
    svc = linux_setupd.LinuxSetupService(bus=None)

    import asyncio

    async def run():
        await svc.SetSettings.__wrapped__(svc, "mail.recipient", '"a@b.c"')

    asyncio.run(run())
    assert applied == [("mail.recipient", "a@b.c")]
    assert store.get("mail.recipient") == "a@b.c"
