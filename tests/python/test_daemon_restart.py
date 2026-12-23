"""Who restarts the daemon after a harden run that the daemon started.

harden installs the daemon's code and unit anew, so the daemon has to be
restarted to load them. The script runs as a child of the daemon's service
and cannot do that itself without ending its own run; the daemon does it,
after it has answered its caller.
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

PLAN = {"mode": "plan", "profile": "desktop", "actions": []}
META = {"ok": True, "mode": "harden", "returncode": 0, "findings": []}


@pytest.fixture
def events(monkeypatch):
    """A service whose authorization passes; records what happens in order.

    Every run_provision call is recorded as ("run", mode, extra_env), every
    request to restart the daemon as ("restart",). The restart is asked for
    without delay, so a test only has to let the event loop turn once.
    """
    recorded = []

    async def allow(bus, action_id=auth.ACTION_ID):
        return True

    def run_provision(mode, **kwargs):
        recorded.append(("run", mode, dict(kwargs.get("extra_env") or {})))
        return True, dict(META, mode=mode)

    monkeypatch.setattr(auth, "require_authorization", allow)
    monkeypatch.setattr(linux_setupd, "run_plan", lambda profile: PLAN)
    monkeypatch.setattr(linux_setupd, "run_provision", run_provision)
    monkeypatch.setattr(linux_setupd, "_restart_self", lambda: recorded.append(("restart",)))
    monkeypatch.setattr(linux_setupd, "RESTART_DELAY_SEC", 0)
    return recorded


def _call(method_call, events=None):
    """Run one daemon method as the caller ":1.42".

    Returns the reply and what had happened when the method returned; the
    loop then turns a few times so that scheduled work can run.
    """
    async def run():
        token = auth.current_sender.set(":1.42")
        try:
            reply = await method_call()
            at_reply = list(events) if events is not None else None
            await asyncio.sleep(0.05)
            return reply, at_reply
        finally:
            auth.current_sender.reset(token)

    return asyncio.run(run())


def _harden(svc):
    async def preview_then_harden():
        await svc.Preview.__wrapped__(svc, "desktop")
        return await svc.Harden.__wrapped__(svc, "desktop")

    return preview_then_harden


def test_harden_tells_the_script_that_the_daemon_started_it(events):
    svc = linux_setupd.LinuxSetupService(bus=None)
    reply, _ = _call(_harden(svc), events)
    assert json.loads(reply)["ok"] is True
    kind, mode, extra_env = events[0]
    assert (kind, mode) == ("run", "harden")
    assert extra_env["LS_DAEMON_RUN"] == "1"


def test_harden_restarts_the_daemon_only_after_it_has_answered(events):
    svc = linux_setupd.LinuxSetupService(bus=None)
    _, at_reply = _call(_harden(svc), events)
    # When the method returned, the run was done and no restart was asked for.
    assert [e[0] for e in at_reply] == ["run"]
    # Afterwards exactly one restart follows.
    assert [e[0] for e in events] == ["run", "restart"]


def test_audit_neither_marks_the_run_nor_restarts_the_daemon(events):
    svc = linux_setupd.LinuxSetupService(bus=None)

    async def audit():
        return await svc.Audit.__wrapped__(svc, "desktop", False)

    _call(audit, events)
    assert events == [("run", "audit", {})]


def test_fix_neither_marks_the_run_nor_restarts_the_daemon(events):
    svc = linux_setupd.LinuxSetupService(bus=None)

    async def fix():
        return await svc.Fix.__wrapped__(svc, "lynis.KRNL-5830")

    _call(fix, events)
    assert events == [("run", "fix", {})]


class _Popen:
    calls = []

    def __init__(self, argv, **kwargs):
        _Popen.calls.append(argv)


@pytest.fixture
def popen(monkeypatch):
    _Popen.calls = []
    monkeypatch.setattr(linux_setupd.subprocess, "Popen", _Popen)
    return _Popen.calls


def test_restart_is_queued_at_systemd_without_waiting_for_it(popen, monkeypatch):
    monkeypatch.setattr(linux_setupd.os, "geteuid", lambda: 0)
    assert linux_setupd._restart_self() is True
    assert popen == [["systemctl", "--no-block", "restart", "linux-setupd.service"]]


def test_no_restart_is_asked_for_when_the_daemon_is_not_root(popen, monkeypatch):
    monkeypatch.setattr(linux_setupd.os, "geteuid", lambda: 1000)
    assert linux_setupd._restart_self() is False
    assert popen == []


def test_a_missing_systemctl_does_not_take_the_daemon_down(monkeypatch):
    def no_systemctl(argv, **kwargs):
        raise FileNotFoundError(argv[0])

    monkeypatch.setattr(linux_setupd.os, "geteuid", lambda: 0)
    monkeypatch.setattr(linux_setupd.subprocess, "Popen", no_systemctl)
    assert linux_setupd._restart_self() is False
