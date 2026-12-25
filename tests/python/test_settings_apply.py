"""Tests for issue #109: apply_system_setting and SetSettings wiring."""

import json
import os

import pytest

from backend import services as backend
from backend import linux_setupd
from backend.storage import settings


@pytest.fixture(autouse=True)
def backup_dir(tmp_path, monkeypatch):
    # A setting may back up the file it rewrites: never into the system's
    # backup directory from a test.
    monkeypatch.setenv("LS_BACKUP_DIR", str(tmp_path / "backups"))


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
    # A systemctl that does nothing, so that no unit of the test machine is
    # reloaded; every other command runs.
    stub = tmp_path / "bin"
    stub.mkdir()
    (stub / "systemctl").write_text("#!/usr/bin/env bash\nexit 0\n", encoding="utf-8")
    (stub / "systemctl").chmod(0o755)
    monkeypatch.setenv("PATH", f"{stub}:{os.environ['PATH']}")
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

    from backend import auth

    monkeypatch.setattr(auth, "require_authorization", allow)
    svc = linux_setupd.LinuxSetupService(bus=None)

    import asyncio

    async def run():
        await svc.SetSettings.__wrapped__(svc, "mail.recipient", '"a@b.c"')

    asyncio.run(run())
    assert applied == [("mail.recipient", "a@b.c")]
    assert store.get("mail.recipient") == "a@b.c"


def test_a_value_that_could_not_be_applied_is_not_stored(tmp_path, monkeypatch):
    # SetSettings stores a value only once it is applied: when the apply
    # fails (a failed backup included), settings.json keeps the value it
    # held, so the next harden does not apply the other one, and the caller
    # gets the error as before.
    import asyncio

    from dbus_next.errors import DBusError

    from backend import auth

    path = tmp_path / "sys.json"
    before = settings.SettingsStore(path, settings.SYSTEM_SCHEMA)
    before.set("mail.recipient", "old@example.org")
    before.save()
    # As in the daemon: each call reads the store anew from its file.
    monkeypatch.setattr(settings, "system_store",
                        lambda: settings.SettingsStore(path, settings.SYSTEM_SCHEMA))

    def fails(key, value):
        raise OSError(f"no backup of {key} could be taken, so it is left as it was")

    monkeypatch.setattr(linux_setupd, "apply_system_setting", fails)

    async def allow(bus, action_id=None):
        return True

    monkeypatch.setattr(auth, "require_authorization", allow)
    svc = linux_setupd.LinuxSetupService(bus=None)

    async def run():
        await svc.SetSettings.__wrapped__(svc, "mail.recipient", '"new@example.org"')

    with pytest.raises(DBusError) as exc:
        asyncio.run(run())
    assert exc.value.type == "org.astrapi.LinuxSetup1.Error.ApplyFailed"
    assert "no backup of mail.recipient could be taken" in exc.value.text
    stored = settings.SettingsStore(path, settings.SYSTEM_SCHEMA)
    assert stored.get("mail.recipient") == "old@example.org"


def test_a_value_is_stored_once_it_is_applied(tmp_path, monkeypatch):
    import asyncio

    from backend import auth

    path = tmp_path / "sys.json"
    monkeypatch.setattr(settings, "system_store",
                        lambda: settings.SettingsStore(path, settings.SYSTEM_SCHEMA))
    seen = []

    def apply(key, value):
        # What settings.json holds while the value is applied.
        seen.append(settings.SettingsStore(path, settings.SYSTEM_SCHEMA).get(key))

    monkeypatch.setattr(linux_setupd, "apply_system_setting", apply)

    async def allow(bus, action_id=None):
        return True

    monkeypatch.setattr(auth, "require_authorization", allow)
    svc = linux_setupd.LinuxSetupService(bus=None)

    async def run():
        return await svc.SetSettings.__wrapped__(svc, "mail.recipient", '"new@example.org"')

    reply = asyncio.run(run())
    assert seen == [""]
    assert json.loads(reply)["mail.recipient"] == "new@example.org"
    assert settings.SettingsStore(path, settings.SYSTEM_SCHEMA).get("mail.recipient") == "new@example.org"


@pytest.mark.parametrize("put_back_fails", [False, True], ids=["put-back", "put-back-fails"])
def test_a_value_applied_but_not_stored_is_put_back_and_the_error_says_where_the_system_is(
        tmp_path, monkeypatch, put_back_fails):
    # settings.json cannot be written after the value was applied: the
    # stored value is applied again, so that system and store agree, and the
    # error says which value the system holds.
    import asyncio

    from dbus_next.errors import DBusError

    from backend import auth

    path = tmp_path / "sys.json"
    before = settings.SettingsStore(path, settings.SYSTEM_SCHEMA)
    before.set("mail.recipient", "old@example.org")
    before.save()
    store = settings.SettingsStore(path, settings.SYSTEM_SCHEMA)

    def save():
        raise OSError("settings.json cannot be written")

    monkeypatch.setattr(store, "save", save)
    monkeypatch.setattr(settings, "system_store", lambda: store)
    applied = []

    def apply(key, value):
        applied.append((key, value))
        if put_back_fails and len(applied) == 2:
            raise OSError("the second apply failed")

    monkeypatch.setattr(linux_setupd, "apply_system_setting", apply)

    async def allow(bus, action_id=None):
        return True

    monkeypatch.setattr(auth, "require_authorization", allow)
    svc = linux_setupd.LinuxSetupService(bus=None)

    async def run():
        await svc.SetSettings.__wrapped__(svc, "mail.recipient", '"new@example.org"')

    with pytest.raises(DBusError) as exc:
        asyncio.run(run())
    assert exc.value.type == "org.astrapi.LinuxSetup1.Error.ApplyFailed"
    assert applied == [("mail.recipient", "new@example.org"),
                       ("mail.recipient", "old@example.org")]
    assert "settings.json could not be written (settings.json cannot be written)" in exc.value.text
    if put_back_fails:
        assert "the second apply failed" in exc.value.text
        assert "the system holds the new value and settings.json the old one" in exc.value.text
    else:
        assert "the system holds it as before" in exc.value.text
    assert settings.SettingsStore(path, settings.SYSTEM_SCHEMA).get("mail.recipient") == "old@example.org"
