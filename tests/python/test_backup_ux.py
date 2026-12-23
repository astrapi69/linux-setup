"""Tests for issue #128: backup browser UX — location, origin, content view."""

import asyncio
import json
import xml.etree.ElementTree as ET
from pathlib import Path

from backend import linux_setup_backend as backend
from backend import linux_setupd

REPO_ROOT = Path(__file__).resolve().parents[2]


def test_read_backup_returns_path_and_content(tmp_path, monkeypatch):
    monkeypatch.setenv("LS_BACKUP_DIR", str(tmp_path))
    (tmp_path / "sshd_config_2026-01-01_000000").write_text("PasswordAuthentication yes\n")
    result = backend.read_backup("sshd_config_2026-01-01_000000")
    assert result["path"] == str(tmp_path / "sshd_config_2026-01-01_000000")
    assert "PasswordAuthentication yes" in result["content"]


def test_read_backup_rejects_path_traversal(tmp_path, monkeypatch):
    monkeypatch.setenv("LS_BACKUP_DIR", str(tmp_path))
    result = backend.read_backup("../../etc/shadow")
    assert "error" in result


def test_read_backup_missing_file(tmp_path, monkeypatch):
    monkeypatch.setenv("LS_BACKUP_DIR", str(tmp_path))
    result = backend.read_backup("nope")
    assert "error" in result


def test_daemon_read_backup_delegates(monkeypatch):
    from backend import auth

    async def allow(bus, action_id=auth.ACTION_ID):
        return True

    monkeypatch.setattr(auth, "require_authorization", allow)
    monkeypatch.setattr(linux_setupd, "read_backup", lambda name: {"path": "/x", "content": "y"})
    svc = linux_setupd.LinuxSetupService(bus=None)

    async def run():
        reply = await svc.ReadBackup.__wrapped__(svc, "b1")
        assert json.loads(reply)["content"] == "y"

    asyncio.run(run())


def test_contract_and_client_have_read_backup():
    xml = REPO_ROOT / "backend" / "dbus-interfaces" / "org.astrapi.LinuxSetup1.xml"
    methods = {m.get("name") for m in ET.parse(xml).getroot().iter("method")}
    assert "ReadBackup" in methods
    from gui.backend_client import BackendClient

    assert hasattr(BackendClient, "read_backup")


def test_gui_backup_dialog_shows_location_origin_and_content():
    src = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
    assert "/var/backups/linux-setup" in src, "must show where backups live"
    assert "automatically" in src, "must explain backups are created by harden/fix"
    assert "read_backup" in src, "must fetch content for inspection"
    assert "_confirm_restore" in src
    idx = src.index("def _confirm_restore")
    body = src[idx:src.find("\n    async def ", idx + 1)]
    assert "setDetailedText" in body, "restore confirmation must offer the content"
