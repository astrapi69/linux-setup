"""Tests for issue #86 phase B: preview + consent flow.

The daemon exposes a read-only Preview method; the GUI must show the plan
and ask for explicit consent before applying root changes, then report
the outcome. Qt-free formatting lives in gui/consent.py so it is testable
without PySide6 (not installed in CI).
"""

import json
import xml.etree.ElementTree as ET
from pathlib import Path

from backend import services
from backend import linux_setupd
from gui import consent

REPO_ROOT = Path(__file__).resolve().parents[2]

PLAN = {
    "mode": "plan",
    "profile": "server",
    "actions": [
        {"type": "package", "target": "falco", "action": "install"},
        {"type": "config", "target": "/etc/sysctl.d/99-linux-setup.conf",
         "action": "create", "detail": "/repo/security/config/sysctl-hardening.conf"},
        {"type": "firewall", "target": "ufw", "action": "apply",
         "detail": "default deny outgoing"},
    ],
}


def test_run_plan_invokes_plan_mode_and_returns_json(monkeypatch, tmp_path):
    captured = {}

    def fake_run(cmd, **kwargs):
        captured["cmd"] = cmd
        plan_path = kwargs["env"]["LS_PLAN_OUT"]
        Path(plan_path).write_text(json.dumps(PLAN), encoding="utf-8")

        class P:
            returncode = 0
            stderr = ""

        return P()

    monkeypatch.setattr(services.subprocess, "run", fake_run)
    result = services.run_plan("server")
    assert result == PLAN
    assert "plan" in captured["cmd"]
    assert "--profile" in captured["cmd"]
    assert "server" in captured["cmd"]


def test_run_plan_makes_the_plan_with_the_extra_environment(monkeypatch):
    """The daemon passes its caller (SUDO_USER), as it does to run_provision;
    the plan file stays the backend's own choice."""
    captured = {}

    def fake_run(cmd, **kwargs):
        captured["env"] = kwargs["env"]
        Path(kwargs["env"]["LS_PLAN_OUT"]).write_text(json.dumps(PLAN), encoding="utf-8")

        class P:
            returncode = 0
            stderr = ""

        return P()

    monkeypatch.setattr(services.subprocess, "run", fake_run)
    result = services.run_plan(
        "server", extra_env={"SUDO_USER": "alice", "HOME": "/root", "LS_PLAN_OUT": "/elsewhere"})
    assert result == PLAN
    assert captured["env"]["SUDO_USER"] == "alice"
    assert captured["env"]["HOME"] == "/root"
    assert captured["env"]["LS_PLAN_OUT"] != "/elsewhere"


def test_run_plan_reports_errors_without_raising(monkeypatch):
    def fake_run(cmd, **kwargs):
        class P:
            returncode = 1
            stderr = "Unknown profile: nope"

        return P()

    monkeypatch.setattr(services.subprocess, "run", fake_run)
    result = services.run_plan("nope")
    assert "error" in result
    assert result["actions"] == []


def test_daemon_preview_delegates_to_run_plan(monkeypatch):
    # Which authorization Preview asks for is test_daemon_method_authorization.py's.
    from backend import auth

    async def allow(bus, action_id=auth.ACTION_ID):
        return True

    monkeypatch.setattr(auth, "require_authorization", allow)
    monkeypatch.setattr(linux_setupd, "run_plan", lambda profile, **kwargs: PLAN)
    svc = linux_setupd.LinuxSetupService(bus=None)
    import asyncio

    async def run():
        reply = await svc.Preview.__wrapped__(svc, "server")
        assert json.loads(reply) == PLAN

    asyncio.run(run())


def test_preview_computes_no_plan_without_the_read_authorization(monkeypatch):
    """Preview runs the plan as root: it asks for org.astrapi.linux-setup.read
    first (the decision of 2026-12-24), and a refusal ends it before the plan."""
    from backend import auth
    from dbus_next.errors import DBusError

    asked = []
    planned = []

    async def deny(bus, action_id=auth.ACTION_ID):
        asked.append(action_id)
        raise DBusError("org.freedesktop.DBus.Error.AccessDenied", "denied")

    monkeypatch.setattr(auth, "require_authorization", deny)
    # The plan runs scripts/check-ssh-key-login.sh for the caller: neither
    # the caller's environment nor the plan, so no check, without the read
    # authorization.
    monkeypatch.setattr(linux_setupd, "run_plan",
                        lambda profile, **kwargs: planned.append(profile) or PLAN)
    svc = linux_setupd.LinuxSetupService(bus=None)
    looked_up = []

    async def caller_env():
        looked_up.append(True)
        return {}

    monkeypatch.setattr(svc, "_caller_env", caller_env)
    import asyncio

    async def run():
        token = auth.current_sender.set(":1.42")
        try:
            await svc.Preview.__wrapped__(svc, "desktop")
        except DBusError as e:
            return e.type
        finally:
            auth.current_sender.reset(token)
        return "ran"

    assert asyncio.run(run()) == "org.freedesktop.DBus.Error.AccessDenied"
    assert asked == ["org.astrapi.linux-setup.read"]
    assert planned == []
    assert looked_up == []
    assert svc._preview_hashes == {}


def test_contract_xml_declares_preview():
    xml = REPO_ROOT / "backend" / "dbus-interfaces" / "org.astrapi.LinuxSetup1.xml"
    root = ET.parse(xml).getroot()
    methods = {
        m.get("name"): m
        for m in root.iter("method")
    }
    assert "Preview" in methods
    args = [(a.get("direction"), a.get("type")) for a in methods["Preview"].findall("arg")]
    assert ("in", "s") in args
    assert ("out", "s") in args


def test_backend_client_has_preview():
    from gui.backend_client import BackendClient

    assert hasattr(BackendClient, "preview")


def test_format_plan_lists_changes_and_consent_notice():
    text = consent.format_plan(PLAN)
    assert "server" in text
    assert "/etc/sysctl.d/99-linux-setup.conf" in text
    assert "deny outgoing" in text
    assert "falco" in text
    assert "Nothing has been changed yet" in text


def test_format_plan_surfaces_errors():
    text = consent.format_plan({"error": "boom", "actions": []})
    assert "boom" in text


def test_format_applied_reports_status_and_findings():
    meta = {
        "mode": "harden",
        "profile": "desktop",
        "ok": True,
        "returncode": 0,
        "findings": [{"severity": "high", "title": "Something"}],
        "artifacts": {"report_md": "/var/lib/linux-setup/reports/latest.md"},
    }
    text = consent.format_applied(meta)
    assert "harden" in text
    assert "ok" in text
    assert "1" in text
    assert "Something" in text
    assert "latest.md" in text


def test_gui_says_that_the_preview_and_the_apply_may_ask_for_authentication():
    # Qt code, not importable in CI: the texts are checked in the source.
    import ast

    path = REPO_ROOT / "gui" / "main_window.py"
    src = path.read_text(encoding="utf-8")
    bodies = {
        node.name: ast.get_source_segment(src, node)
        for node in ast.walk(ast.parse(src))
        if isinstance(node, ast.AsyncFunctionDef)
    }
    assert '"Preparing preview (authentication may be required)"' in bodies["apply_all_safe"]
    assert '"Applying (authentication may be required)"' in bodies["_apply_harden"]


def test_gui_wires_preview_before_apply():
    """Pin: the GUI must preview and ask consent before harden/fix."""
    src = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
    assert "client.preview" in src, "GUI must fetch a preview before applying"
    # the consent dialog gets the plan through harden_review_texts, whose
    # body is format_plan (tested in test_gui_truthful_status.py)
    assert "harden_review_texts" in src
    assert consent.harden_review_texts(PLAN)[1] == consent.format_plan(PLAN)
    assert "format_applied" in src
    assert "QMessageBox" in src
    # harden call must come after the consent dialog, not before
    assert src.index("client.preview") < src.index("client.harden")
