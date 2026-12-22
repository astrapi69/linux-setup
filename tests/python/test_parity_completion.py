"""Tests for the final parity step (#75, #76, #78): AIDE check, compliance
scan and rollback browser reachable from the GUI via the daemon."""

import asyncio
import json
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))

import linux_setup_backend as backend  # noqa: E402
import linux_setupd  # noqa: E402

REPORT = {"source": "aide", "findings": []}


def _fake_run_factory(captured, payload):
    def fake_run(cmd, **kwargs):
        captured["cmd"] = cmd
        if "--json-out" in cmd:
            out = cmd[cmd.index("--json-out") + 1]
            Path(out).write_text(json.dumps(payload), encoding="utf-8")

        class P:
            returncode = 0
            stdout = "backup_a\nbackup_b\n"
            stderr = ""

        return P()

    return fake_run


def test_run_aide_check_invokes_check_aide(monkeypatch):
    captured = {}
    monkeypatch.setattr(backend.subprocess, "run", _fake_run_factory(captured, REPORT))
    assert backend.run_aide_check()["findings"] == REPORT["findings"]
    assert any("check-aide.sh" in str(c) for c in captured["cmd"])


def test_run_compliance_scan_passes_profile(monkeypatch):
    captured = {}
    monkeypatch.setattr(backend.subprocess, "run", _fake_run_factory(captured, REPORT))
    backend.run_compliance_scan("cis_level1")
    assert any("compliance-scan.sh" in str(c) for c in captured["cmd"])
    assert "cis_level1" in captured["cmd"]


def test_list_backups_parses_lines(monkeypatch):
    captured = {}
    monkeypatch.setattr(backend.subprocess, "run", _fake_run_factory(captured, REPORT))
    result = backend.list_backups()
    assert result["backups"] == ["backup_a", "backup_b"]
    cmd = captured["cmd"]
    assert "rollback.sh" in str(cmd) and "--list" in cmd


def test_restore_backup_passes_args(monkeypatch):
    captured = {}
    monkeypatch.setattr(backend.subprocess, "run", _fake_run_factory(captured, REPORT))
    result = backend.restore_backup("/var/backups/x", "/etc/x")
    assert result["ok"] is True
    cmd = captured["cmd"]
    assert "rollback.sh" in str(cmd) and "--restore" in cmd
    assert "/var/backups/x" in cmd and "/etc/x" in cmd


def test_daemon_methods_delegate(monkeypatch):
    monkeypatch.setattr(linux_setupd, "run_aide_check", lambda: REPORT)
    monkeypatch.setattr(linux_setupd, "run_compliance_scan", lambda profile: REPORT)
    monkeypatch.setattr(linux_setupd, "list_backups", lambda: {"backups": ["b1"]})
    svc = linux_setupd.LinuxSetupService(bus=None)

    async def run():
        assert json.loads(await svc.AideCheck.__wrapped__(svc)) == REPORT
        assert json.loads(await svc.ComplianceScan.__wrapped__(svc, "cis")) == REPORT
        assert json.loads(svc.ListBackups.__wrapped__(svc)) == {"backups": ["b1"]}

    asyncio.run(run())


def test_restore_backup_requires_polkit(monkeypatch):
    import auth
    from dbus_next.errors import DBusError

    async def deny(bus, action_id=auth.ACTION_ID):
        raise DBusError("org.freedesktop.DBus.Error.AccessDenied", "denied")

    monkeypatch.setattr(auth, "require_authorization", deny)
    called = []
    monkeypatch.setattr(linux_setupd, "restore_backup", lambda *a: called.append(a) or {"ok": True})
    svc = linux_setupd.LinuxSetupService(bus=None)

    async def run():
        with pytest.raises(DBusError):
            await svc.RestoreBackup.__wrapped__(svc, "/var/backups/x", "/etc/x")

    asyncio.run(run())
    assert called == []


def test_contract_xml_declares_new_methods():
    xml = REPO_ROOT / "backend" / "dbus-interfaces" / "org.astrapi.LinuxSetup1.xml"
    methods = {m.get("name") for m in ET.parse(xml).getroot().iter("method")}
    for name in ("AideCheck", "ComplianceScan", "ListBackups", "RestoreBackup"):
        assert name in methods


def test_backend_client_has_new_methods():
    from gui.backend_client import BackendClient

    for name in ("aide_check", "compliance_scan", "list_backups", "restore_backup"):
        assert hasattr(BackendClient, name)


def test_gui_wires_aide_compliance_backups():
    src = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
    assert "AIDE Check" in src
    assert "Compliance Scan" in src
    assert "Backups" in src
    assert "client.aide_check" in src
    assert "client.compliance_scan" in src
    assert "client.list_backups" in src
    assert "client.restore_backup" in src
    # restore must ask consent before calling the daemon
    assert src.index("QMessageBox") < src.index("client.restore_backup")
