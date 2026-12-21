"""Tests for issue #86: bind Harden consent to the exact previewed plan.

The daemon remembers the hash of the plan returned by Preview (per
caller). Harden re-computes the plan and refuses to apply when there was
no preview or the plan changed since consent (TOCTOU protection).
"""

import asyncio
import json
import sys
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))

import auth  # noqa: E402
import linux_setupd  # noqa: E402
from dbus_next.errors import DBusError  # noqa: E402

PLAN_A = {"mode": "plan", "profile": "desktop", "actions": [{"type": "package", "target": "falco", "action": "install"}]}
PLAN_B = {"mode": "plan", "profile": "desktop", "actions": [{"type": "package", "target": "aide", "action": "install"}]}
META = {"ok": True, "mode": "harden", "returncode": 0, "findings": []}


@pytest.fixture
def svc(monkeypatch):
    async def allow(bus, action_id=auth.ACTION_ID):
        return True

    monkeypatch.setattr(auth, "require_authorization", allow)
    monkeypatch.setattr(linux_setupd, "run_provision", lambda *a, **k: (True, META))
    return linux_setupd.LinuxSetupService(bus=None)


def _with_sender(sender):
    return auth.current_sender.set(sender)


def test_harden_without_preview_is_refused(svc, monkeypatch):
    monkeypatch.setattr(linux_setupd, "run_plan", lambda profile: PLAN_A)

    async def run():
        token = _with_sender(":1.10")
        try:
            with pytest.raises(DBusError) as exc:
                await svc.Harden.__wrapped__(svc, "desktop")
            assert "PlanChanged" in exc.value.type
        finally:
            auth.current_sender.reset(token)

    asyncio.run(run())


def test_harden_after_matching_preview_applies(svc, monkeypatch):
    monkeypatch.setattr(linux_setupd, "run_plan", lambda profile: PLAN_A)
    calls = []
    monkeypatch.setattr(linux_setupd, "run_provision", lambda *a, **k: calls.append(a) or (True, META))

    async def run():
        token = _with_sender(":1.11")
        try:
            await svc.Preview.__wrapped__(svc, "desktop")
            reply = await svc.Harden.__wrapped__(svc, "desktop")
            assert json.loads(reply)["ok"] is True
            assert calls and calls[0][0] == "harden"
        finally:
            auth.current_sender.reset(token)

    asyncio.run(run())


def test_harden_refused_when_plan_changed_since_preview(svc, monkeypatch):
    plans = iter([PLAN_A, PLAN_B])
    monkeypatch.setattr(linux_setupd, "run_plan", lambda profile: next(plans))

    async def run():
        token = _with_sender(":1.12")
        try:
            await svc.Preview.__wrapped__(svc, "desktop")
            with pytest.raises(DBusError) as exc:
                await svc.Harden.__wrapped__(svc, "desktop")
            assert "PlanChanged" in exc.value.type
        finally:
            auth.current_sender.reset(token)

    asyncio.run(run())


def test_preview_hashes_are_per_caller(svc, monkeypatch):
    monkeypatch.setattr(linux_setupd, "run_plan", lambda profile: PLAN_A)

    async def run():
        t1 = _with_sender(":1.20")
        try:
            await svc.Preview.__wrapped__(svc, "desktop")
        finally:
            auth.current_sender.reset(t1)
        t2 = _with_sender(":1.21")
        try:
            with pytest.raises(DBusError):
                await svc.Harden.__wrapped__(svc, "desktop")
        finally:
            auth.current_sender.reset(t2)

    asyncio.run(run())
