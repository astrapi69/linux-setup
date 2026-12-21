"""Tests for issue #88 part 2: settings via D-Bus and CLI.

System-level settings are exposed by the daemon (GetSettings read-only,
SetSettings guarded by polkit). The CLI config subcommand manages the
user-level store directly (no root).
"""

import asyncio
import json
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))

import auth  # noqa: E402
import linux_setupd  # noqa: E402
import settings  # noqa: E402
from dbus_next.errors import DBusError  # noqa: E402


@pytest.fixture
def sys_store(tmp_path, monkeypatch):
    store = settings.SettingsStore(tmp_path / "sys.json", settings.SYSTEM_SCHEMA)
    monkeypatch.setattr(settings, "system_store", lambda: store)
    return store


@pytest.fixture
def svc(monkeypatch, sys_store):
    async def allow(bus, action_id=auth.ACTION_ID):
        return True

    monkeypatch.setattr(auth, "require_authorization", allow)
    return linux_setupd.LinuxSetupService(bus=None)


def test_get_settings_returns_system_store(svc, sys_store):
    reply = svc.GetSettings.__wrapped__(svc)
    data = json.loads(reply)
    assert data["timer.schedule"] == "daily-07:00"
    assert "process.allowlist" in data


def test_set_settings_requires_polkit(monkeypatch, sys_store):
    async def deny(bus, action_id=auth.ACTION_ID):
        raise DBusError("org.freedesktop.DBus.Error.AccessDenied", "denied")

    monkeypatch.setattr(auth, "require_authorization", deny)
    svc = linux_setupd.LinuxSetupService(bus=None)

    async def run():
        with pytest.raises(DBusError) as exc:
            await svc.SetSettings.__wrapped__(svc, "mail.recipient", '"a@b.c"')
        assert "AccessDenied" in exc.value.type

    asyncio.run(run())
    assert sys_store.get("mail.recipient") == ""


def test_set_settings_persists_valid_values(svc, sys_store):
    async def run():
        reply = await svc.SetSettings.__wrapped__(svc, "process.allowlist", '["/opt/tool"]')
        assert json.loads(reply)["process.allowlist"] == ["/opt/tool"]

    asyncio.run(run())
    assert sys_store.get("process.allowlist") == ["/opt/tool"]
    # persisted to disk
    fresh = settings.SettingsStore(sys_store.path, settings.SYSTEM_SCHEMA)
    assert fresh.get("process.allowlist") == ["/opt/tool"]


def test_set_settings_rejects_unknown_keys_and_bad_values(svc):
    async def run():
        with pytest.raises(DBusError) as exc:
            await svc.SetSettings.__wrapped__(svc, "no.such.key", "1")
        assert "InvalidArgs" in exc.value.type
        with pytest.raises(DBusError) as exc:
            await svc.SetSettings.__wrapped__(svc, "updates.auto", '"maybe"')
        assert "InvalidArgs" in exc.value.type

    asyncio.run(run())


def test_contract_xml_declares_settings_methods():
    xml = REPO_ROOT / "backend" / "dbus-interfaces" / "org.astrapi.LinuxSetup1.xml"
    methods = {m.get("name") for m in ET.parse(xml).getroot().iter("method")}
    assert "GetSettings" in methods
    assert "SetSettings" in methods


def test_backend_client_has_settings_methods():
    from gui.backend_client import BackendClient

    assert hasattr(BackendClient, "get_settings")
    assert hasattr(BackendClient, "set_settings")


def _cli(monkeypatch, argv, store):
    import linux_setup_cli as cli

    monkeypatch.setattr(settings, "user_store", lambda: store)
    monkeypatch.setattr(sys, "argv", ["linux-setup-cli"] + argv)
    code = 0
    try:
        cli.main()
    except SystemExit as exc:
        code = exc.code or 0
    return code


def test_cli_config_set_get_list(tmp_path, monkeypatch, capsys):
    store = settings.SettingsStore(tmp_path / "user.json", settings.USER_SCHEMA)
    assert _cli(monkeypatch, ["config", "set", "profile.default", "server"], store) == 0
    capsys.readouterr()
    assert _cli(monkeypatch, ["config", "get", "profile.default"], store) == 0
    assert "server" in capsys.readouterr().out
    assert _cli(monkeypatch, ["config", "list"], store) == 0
    out = capsys.readouterr().out
    assert "profile.default" in out
    assert "gui.refresh_interval_sec" in out


def test_cli_config_rejects_unknown_keys(tmp_path, monkeypatch):
    store = settings.SettingsStore(tmp_path / "user.json", settings.USER_SCHEMA)
    assert _cli(monkeypatch, ["config", "set", "bogus.key", "1"], store) != 0
