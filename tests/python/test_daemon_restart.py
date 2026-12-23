"""Who restarts the daemon after a harden run that the daemon started.

harden installs the daemon's code and unit anew, so the daemon has to be
restarted to load them. The script runs as a child of the daemon's service
and cannot do that itself without ending its own run; the daemon does it,
after it has answered its caller.

RL-002 commit 1: these tests pin today's behaviour; the fix turns the
assertions marked PIN.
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
def runs(monkeypatch):
    """A service whose authorization passes; records every run_provision call."""
    recorded = []

    async def allow(bus, action_id=auth.ACTION_ID):
        return True

    def run_provision(*args, **kwargs):
        recorded.append((args, kwargs))
        return True, META

    monkeypatch.setattr(auth, "require_authorization", allow)
    monkeypatch.setattr(linux_setupd, "run_plan", lambda profile: PLAN)
    monkeypatch.setattr(linux_setupd, "run_provision", run_provision)
    return recorded


def _call(coroutine_factory, settle=0.0):
    """Run one daemon method as the caller ":1.42" and let the loop settle."""
    async def run():
        token = auth.current_sender.set(":1.42")
        try:
            reply = await coroutine_factory()
            await asyncio.sleep(settle)
            return reply
        finally:
            auth.current_sender.reset(token)

    return asyncio.run(run())


def _harden(svc):
    async def preview_then_harden():
        await svc.Preview.__wrapped__(svc, "desktop")
        return await svc.Harden.__wrapped__(svc, "desktop")

    return preview_then_harden


def test_harden_tells_the_script_that_the_daemon_started_it(runs):
    svc = linux_setupd.LinuxSetupService(bus=None)
    reply = _call(_harden(svc))
    assert json.loads(reply)["ok"] is True
    (args, kwargs), = runs
    assert args[0] == "harden"
    # PIN: nothing tells the script, so it restarts the service it runs in.
    assert "LS_DAEMON_RUN" not in kwargs["extra_env"]


def test_daemon_has_no_way_to_restart_itself_yet():
    # PIN: the fix adds linux_setupd._restart_self and calls it after a
    # harden run has been answered.
    assert not hasattr(linux_setupd, "_restart_self")
