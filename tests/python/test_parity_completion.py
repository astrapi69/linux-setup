"""Tests for the final parity step (#75, #76, #78): AIDE check, compliance
scan and rollback browser reachable from the GUI via the daemon."""

import ast
import asyncio
import json
import xml.etree.ElementTree as ET
from pathlib import Path

import pytest

from backend import services as backend
from backend import linux_setupd

REPO_ROOT = Path(__file__).resolve().parents[2]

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
    from backend import auth

    async def allow(bus, action_id=auth.ACTION_ID):
        return True

    monkeypatch.setattr(auth, "require_authorization", allow)
    monkeypatch.setattr(linux_setupd, "run_aide_check", lambda: REPORT)
    monkeypatch.setattr(linux_setupd, "run_compliance_scan", lambda profile: REPORT)
    monkeypatch.setattr(linux_setupd, "list_backups", lambda: {"backups": ["b1"]})
    svc = linux_setupd.LinuxSetupService(bus=None)

    async def run():
        assert json.loads(await svc.AideCheck.__wrapped__(svc)) == REPORT
        assert json.loads(await svc.ComplianceScan.__wrapped__(svc, "cis")) == REPORT
        assert json.loads(await svc.ListBackups.__wrapped__(svc)) == {"backups": ["b1"]}

    asyncio.run(run())


def test_restore_backup_requires_polkit(monkeypatch):
    from backend import auth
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


def test_the_contract_declares_each_exported_method_with_its_signature():
    """The interface file and the service name the same methods, each with
    the same argument types (dbus-next exports what the service declares;
    a client that introspects the daemon sees that, not the file)."""
    from dbus_next.service import ServiceInterface

    xml = REPO_ROOT / "backend" / "dbus-interfaces" / "org.astrapi.LinuxSetup1.xml"
    declared = {
        m.get("name"): (
            "".join(a.get("type") for a in m.iter("arg") if a.get("direction") == "in"),
            "".join(a.get("type") for a in m.iter("arg") if a.get("direction") == "out"),
        )
        for m in ET.parse(xml).getroot().iter("method")
    }
    svc = linux_setupd.LinuxSetupService(bus=None)
    exported = {m.name: (m.in_signature, m.out_signature)
                for m in ServiceInterface._get_methods(svc) if not m.disabled}
    assert declared == exported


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


def _restore_consent_problems(src):
    """Return what is wrong with the restore consent flow in `src`.

    The flow: _confirm_restore shows the dialog, returns unless its exec()
    result is accepted, and only then starts _restore_backup, the only place
    that calls client.restore_backup. The source is parsed, not imported,
    because PySide6 is not installed in CI.
    """
    tree = ast.parse(src)
    functions = {
        node.name: node
        for node in ast.walk(tree)
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))
    }

    def calls(root, attr):
        return [
            n
            for n in ast.walk(root)
            if isinstance(n, ast.Call)
            and isinstance(n.func, ast.Attribute)
            and n.func.attr == attr
        ]

    confirm = functions.get("_confirm_restore")
    if confirm is None:
        return ["_confirm_restore is missing"]
    problems = []

    # The guard: a top-level `if <dialog>.exec() ...:` that ends in `return`.
    guard_index = None
    for i, stmt in enumerate(confirm.body):
        if (
            isinstance(stmt, ast.If)
            and calls(stmt.test, "exec")
            and isinstance(stmt.body[-1], ast.Return)
        ):
            guard_index = i
            break
    if guard_index is None:
        problems.append("no `if <dialog>.exec() ...: return` guard in _confirm_restore")

    # The restore starts only after the guard, and not inside it.
    starts = [i for i, stmt in enumerate(confirm.body) if calls(stmt, "_restore_backup")]
    if not starts:
        problems.append("_confirm_restore never starts _restore_backup")
    elif guard_index is None or min(starts) <= guard_index:
        problems.append("_restore_backup is started before the dialog result was checked")

    # No other way to reach the daemon's restore.
    confirm_calls = {id(n) for n in calls(confirm, "_restore_backup")}
    for n in calls(tree, "_restore_backup"):
        if id(n) not in confirm_calls:
            problems.append(f"_restore_backup is called outside _confirm_restore (line {n.lineno})")
    restore = functions.get("_restore_backup")
    inside_restore = {id(n) for n in calls(restore, "restore_backup")} if restore else set()
    for n in calls(tree, "restore_backup"):
        if id(n) not in inside_restore:
            problems.append(f"client.restore_backup is called outside _restore_backup (line {n.lineno})")
    return problems


def test_restore_starts_only_after_the_dialog_was_accepted():
    src = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
    assert _restore_consent_problems(src) == []


_CONSENT_OK = """
class W:
    def _confirm_restore(self, name, target, data):
        box = make_box()
        if box.exec() != OK:
            return
        asyncio.create_task(self._restore_backup(name, target))

    async def _restore_backup(self, item, target):
        await self.client.restore_backup(item, target)
"""


@pytest.mark.parametrize(
    "broken, expected",
    [
        (
            # restore started before the dialog's result is looked at
            _CONSENT_OK.replace(
                "        box = make_box()\n",
                "        box = make_box()\n        asyncio.create_task(self._restore_backup(name, target))\n",
            ),
            "before the dialog result was checked",
        ),
        (
            # the dialog is shown but its result is never checked
            _CONSENT_OK.replace("        if box.exec() != OK:\n            return\n", "        box.exec()\n"),
            "no `if <dialog>.exec()",
        ),
        (
            # the daemon call is reachable without the dialog
            _CONSENT_OK + "\n    def other(self):\n        self.client.restore_backup('x', 'y')\n",
            "client.restore_backup is called outside _restore_backup",
        ),
    ],
    ids=["restore-before-dialog-result", "dialog-result-unchecked", "daemon-call-outside"],
)
def test_restore_consent_check_detects_a_broken_flow(broken, expected):
    assert _restore_consent_problems(_CONSENT_OK) == []
    assert any(expected in p for p in _restore_consent_problems(broken))
