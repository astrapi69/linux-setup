"""Tests for issue #86: bind Harden consent to the exact previewed plan.

The daemon remembers the hash of the plan returned by Preview (per
caller). Harden re-computes the plan and refuses to apply when there was
no preview or the plan changed since consent (TOCTOU protection), and when
no plan could be computed.
"""

import asyncio
import json

import pytest
from dbus_next.errors import DBusError

from backend import auth
from backend import linux_setupd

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


# --- a consent binding exists only for a plan ---------------------------------
# A plan is the document `provision-security.sh plan` writes:
# {"mode": "plan", "profile": <name>, "actions": [...]}. When no plan can be
# computed, run_plan returns an error document instead
# (backend/services.py, run_plan); its json.load of the plan file
# returns whatever JSON the file holds.

ERROR_SCRIPT_FAILED = {"error": "plan failed (rc=1)", "stderr": "Unknown profile: nope",
                       "actions": []}

NOT_A_PLAN = {
    "script-not-found": {"error": "provision-security.sh not found", "actions": []},
    "script-failed": ERROR_SCRIPT_FAILED,
    "plan-file-unreadable": {"error": "Expecting value: line 1 column 1 (char 0)",
                             "actions": []},
    "plan-file-holds-a-list": [],
    "plan-file-holds-null": None,
    "plan-file-object-without-mode": {"profile": "desktop", "actions": []},
    "plan-file-without-profile": {"mode": "plan", "actions": []},
    "plan-file-actions-not-a-list": {"mode": "plan", "profile": "desktop", "actions": {}},
}


def _record_provision(monkeypatch):
    calls = []
    monkeypatch.setattr(linux_setupd, "run_provision",
                        lambda *a, **k: calls.append(a) or (True, META))
    return calls


async def _harden_outcome(svc):
    """("applied", None) when Harden ran, else (D-Bus error name, error text)."""
    try:
        await svc.Harden.__wrapped__(svc, "desktop")
    except DBusError as e:
        return e.type, e.text
    return "applied", None


@pytest.mark.parametrize("doc", list(NOT_A_PLAN.values()), ids=list(NOT_A_PLAN))
def test_harden_after_a_preview_without_a_plan_is_refused(svc, monkeypatch, doc):
    monkeypatch.setattr(linux_setupd, "run_plan", lambda profile: doc)
    calls = _record_provision(monkeypatch)

    async def run():
        token = _with_sender(":1.30")
        try:
            preview = await svc.Preview.__wrapped__(svc, "desktop")
            return preview, await _harden_outcome(svc)
        finally:
            auth.current_sender.reset(token)

    preview, (error, text) = asyncio.run(run())
    # The caller gets an error document, so it can show why: run_plan's own
    # as it is, and for anything else the model refuses the daemon's, which
    # names the problem (issue #146, test_daemon_boundary.py).
    if isinstance(doc, dict) and "error" in doc:
        assert json.loads(preview) == doc
    else:
        reply = json.loads(preview)
        assert reply["actions"] == []
        assert reply["error"].startswith("The plan does not match the model: plan")
    assert error == linux_setupd.PLAN_CHANGED
    assert "no plan could be computed" in text.lower()
    assert calls == []


def test_harden_is_refused_when_no_plan_can_be_computed_at_harden_time(svc, monkeypatch):
    plans = iter([PLAN_A, ERROR_SCRIPT_FAILED])
    monkeypatch.setattr(linux_setupd, "run_plan", lambda profile: next(plans))
    calls = _record_provision(monkeypatch)

    async def run():
        token = _with_sender(":1.31")
        try:
            await svc.Preview.__wrapped__(svc, "desktop")
            return await _harden_outcome(svc)
        finally:
            auth.current_sender.reset(token)

    error, text = asyncio.run(run())
    assert error == linux_setupd.PLAN_CHANGED
    assert "no plan could be computed" in text.lower()
    assert calls == []


def test_a_preview_without_a_plan_ends_the_earlier_binding(svc, monkeypatch):
    plans = iter([PLAN_A, ERROR_SCRIPT_FAILED, PLAN_A])
    monkeypatch.setattr(linux_setupd, "run_plan", lambda profile: next(plans))
    calls = _record_provision(monkeypatch)

    async def run():
        token = _with_sender(":1.32")
        try:
            await svc.Preview.__wrapped__(svc, "desktop")
            bound_to_the_plan = svc._preview_hashes.get(":1.32")
            await svc.Preview.__wrapped__(svc, "desktop")
            after_the_failed_preview = svc._preview_hashes.get(":1.32")
            return bound_to_the_plan, after_the_failed_preview, await _harden_outcome(svc)
        finally:
            auth.current_sender.reset(token)

    bound_to_the_plan, after_the_failed_preview, outcome = asyncio.run(run())
    assert bound_to_the_plan == linux_setupd._plan_hash(PLAN_A)
    assert after_the_failed_preview is None
    # The plan agreed to before the failed preview is not applied.
    assert outcome[0] == linux_setupd.PLAN_CHANGED
    assert calls == []
