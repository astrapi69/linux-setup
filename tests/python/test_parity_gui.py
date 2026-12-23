"""Tests for issue #78 part 2: GUI parity actions.

Process check via a read-only D-Bus method; harden/audit use the user's
default profile from settings instead of a hardcoded value.
"""

import asyncio
import json
import xml.etree.ElementTree as ET
from pathlib import Path

from backend import auth
from backend import linux_setup_backend
from backend import linux_setupd

REPO_ROOT = Path(__file__).resolve().parents[2]

REPORT = {"source": "processes", "checked": 3, "findings": [
    {"id": "proc.tmp_exec", "title": "Executable in world-writable directory",
     "severity": "high", "status": "unfixed", "source": "processes"}]}


def test_run_process_check_invokes_script_and_returns_report(monkeypatch):
    captured = {}

    def fake_run(cmd, **kwargs):
        captured["cmd"] = cmd
        out = cmd[cmd.index("--json-out") + 1]
        Path(out).write_text(json.dumps(REPORT), encoding="utf-8")

        class P:
            returncode = 1
            stdout = ""
            stderr = ""

        return P()

    monkeypatch.setattr(linux_setup_backend.subprocess, "run", fake_run)
    result = linux_setup_backend.run_process_check()
    assert result["findings"] == REPORT["findings"]
    assert any("verify-processes.sh" in str(c) for c in captured["cmd"])


def test_daemon_process_check_delegates(monkeypatch):
    async def allow(bus, action_id=auth.ACTION_ID):
        return True

    monkeypatch.setattr(auth, "require_authorization", allow)
    monkeypatch.setattr(linux_setupd, "run_process_check", lambda: REPORT)
    svc = linux_setupd.LinuxSetupService(bus=None)

    async def run():
        reply = await svc.ProcessCheck.__wrapped__(svc)
        assert json.loads(reply) == REPORT

    asyncio.run(run())


def test_contract_xml_declares_process_check():
    xml = REPO_ROOT / "backend" / "dbus-interfaces" / "org.astrapi.LinuxSetup1.xml"
    methods = {m.get("name") for m in ET.parse(xml).getroot().iter("method")}
    assert "ProcessCheck" in methods


def test_backend_client_has_process_check():
    from gui.backend_client import BackendClient

    assert hasattr(BackendClient, "process_check")


def test_gui_has_process_check_button():
    src = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
    assert "Check Processes" in src
    assert "client.process_check" in src


def test_gui_uses_default_profile_from_settings():
    src = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
    assert "profile.default" in src, "harden/audit must use the configured default profile"
