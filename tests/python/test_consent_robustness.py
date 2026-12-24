"""Tests for issue #113: fix-specific consent, provision timeout, minors."""

import asyncio
import sys

import pytest

from backend import linux_setup_cli as cli
from backend import services as backend
from backend import linux_setupd
from backend.storage import reports as report_store, runs as run_files, state as state_store
from gui import consent


def test_format_fix_plan_describes_known_fixes():
    text = consent.format_fix_plan("ssh.password_auth_enabled")
    assert "PasswordAuthentication" in text
    assert "backup" in text.lower()
    unknown = consent.format_fix_plan("some.unknown_fix")
    assert "some.unknown_fix" in unknown


def test_cli_fix_consent_shows_fix_info_not_harden_plan(monkeypatch, capsys):
    monkeypatch.setattr(sys, "argv", ["linux-setup-cli", "fix", "firewall.disabled"])

    def no_plan(*a, **k):
        raise AssertionError("fix consent must not render the full harden plan")

    monkeypatch.setattr(cli, "run_plan", no_plan)
    calls = []
    monkeypatch.setattr(cli, "run_provision", lambda *a, **k: calls.append(a) or (True, {"ok": True}))

    class FakeStdin:
        def isatty(self):
            return True

    monkeypatch.setattr(sys, "stdin", FakeStdin())
    monkeypatch.setattr("builtins.input", lambda *a: "n")
    try:
        cli.main()
    except SystemExit as exc:
        assert (exc.code or 0) == 0
    out = capsys.readouterr().out
    assert "firewall.disabled" in out
    assert "UFW" in out
    assert calls == []


def test_run_provision_timeout_is_generous(monkeypatch, tmp_path):
    captured = {}

    def fake_run(cmd, **kwargs):
        captured.update(kwargs)

        class P:
            returncode = 0

        return P()

    monkeypatch.setattr(backend.subprocess, "run", fake_run)
    monkeypatch.setattr(run_files, "LOG_BASE", str(tmp_path / "log"))
    monkeypatch.setattr(report_store, "REPORT_DIR", str(tmp_path / "reports"))
    monkeypatch.setattr(state_store, "STATE_DIR", str(tmp_path / "state"))
    monkeypatch.setattr(backend, "_report_path", lambda: str(tmp_path / "latest.md"))
    fake_script = tmp_path / "scripts" / "provision-security.sh"
    fake_script.parent.mkdir(parents=True, exist_ok=True)
    fake_script.write_text("#!/bin/sh\nexit 0\n")
    monkeypatch.setattr(backend, "__file__", str(tmp_path / "backend" / "services.py"))
    backend.run_provision("audit")
    assert captured["timeout"] >= 1800


def test_preview_hash_store_is_bounded(monkeypatch):
    # A plan as `provision-security.sh plan` writes it; only a plan is stored.
    monkeypatch.setattr(linux_setupd, "run_plan",
                        lambda profile, **kwargs: {"mode": "plan", "profile": "desktop", "actions": []})
    svc = linux_setupd.LinuxSetupService(bus=None)
    from backend import auth

    # Which authorization Preview asks for is test_daemon_method_authorization.py's.
    async def allow(bus, action_id=auth.ACTION_ID):
        return True

    monkeypatch.setattr(auth, "require_authorization", allow)

    async def run():
        for i in range(300):
            token = auth.current_sender.set(f":1.{i}")
            try:
                await svc.Preview.__wrapped__(svc, "desktop")
            finally:
                auth.current_sender.reset(token)

    asyncio.run(run())
    assert len(svc._preview_hashes) <= 256
