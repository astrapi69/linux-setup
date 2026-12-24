"""Which methods of the daemon ask for the caller's authorization, and for
which polkit action.

Version tells only the version and asks for nothing. RunOutput asks for
nothing either: it answers only the caller of a run with that run's output,
which the caller's authorization for the run covers (issue #221;
test_run_output.py binds that it tells no other caller anything). Every
other method the service exports asks for the caller's authorization
(auth.require_authorization) before it does anything, and does nothing when
it is refused: the methods that read, Preview among them, for
org.astrapi.linux-setup.read; the methods that change the system for
org.astrapi.linux-setup.manage (the decision of 2026-12-24). The table is
linux_setupd.AUTHORIZATION; ASKS_FOR below is the same table written out,
so a change of either is a change of both.

The methods are taken from the service as dbus-next exports them:
ServiceInterface._get_methods is the list the bus looks a call up in
(dbus_next/message_bus.py, _find_message_handler), so a method added later
is held to the rule without a change here. Each method is called as the bus
calls it, method.fn(interface, *args) (dbus_next/message_bus.py,
_make_method_handler; dbus_next/aio/message_bus.py, _make_method_handler
for a coroutine function).
"""

import asyncio
import inspect
import json
import xml.etree.ElementTree as ET
from pathlib import Path

import pytest
from dbus_next.errors import DBusError
from dbus_next.service import ServiceInterface

from backend import auth
from backend import linux_setupd
from backend.storage import settings

REPO_ROOT = Path(__file__).resolve().parents[2]
CONTRACT = REPO_ROOT / "backend" / "dbus-interfaces" / "org.astrapi.LinuxSetup1.xml"

WITHOUT_AUTHORIZATION = {"Version", "RunOutput"}

READ = "org.astrapi.linux-setup.read"
MANAGE = "org.astrapi.linux-setup.manage"

# The polkit action each method of the service asks for, None for none. Every
# method the service exports has exactly one entry: a method added later
# fails test_every_method_of_the_service_has_an_entry_in_the_table until
# its entry says what it asks for.
ASKS_FOR = {
    "Version": None,
    "Preview": READ,
    "GetLatest": READ,
    "GetSettings": READ,
    "ListBackups": READ,
    "ReadBackup": READ,
    "Audit": READ,
    "ProcessCheck": READ,
    "AideCheck": READ,
    "ComplianceScan": READ,
    "Harden": MANAGE,
    "Fix": MANAGE,
    "RestoreBackup": MANAGE,
    "SetSettings": MANAGE,
    "RunOutput": None,
}

# One argument per D-Bus type the methods take. A method that takes another
# type needs an entry here; the test says which.
SAMPLE_ARGS = {"s": "desktop", "b": True, "t": 0}

PLAN = {"mode": "plan", "profile": "desktop", "actions": []}

# Every function of the backend the daemon's methods start, with what its
# stand-in returns.
BACKEND_RESULTS = {
    "run_provision": (True, {"ok": True, "mode": "audit", "returncode": 0, "findings": []}),
    "run_plan": PLAN,
    "run_process_check": {"source": "processes", "checked": 0, "findings": []},
    "run_aide_check": {"source": "aide", "findings": []},
    "run_compliance_scan": {"source": "openscap", "findings": []},
    "list_backups": {"backups": [], "ok": True},
    "read_backup": {"name": "b", "path": "/var/backups/linux-setup/b", "content": ""},
    "restore_backup": {"ok": True, "returncode": 0, "output": ""},
    "get_latest": {"state": None, "info": "No runs yet."},
    "apply_system_setting": None,
}


class _Store:
    """Stand-in for the system settings store."""

    def as_dict(self):
        return {}

    def set(self, key, value):
        pass

    def save(self):
        pass


@pytest.fixture
def started(monkeypatch):
    """Stand-ins for the work the methods start; returns the log of calls."""
    log = []

    def stand_in(name, result):
        def call(*args, **kwargs):
            log.append(name)
            return result

        return call

    for name, result in BACKEND_RESULTS.items():
        monkeypatch.setattr(linux_setupd, name, stand_in(name, result))
    monkeypatch.setattr(settings, "system_store", stand_in("settings.system_store", _Store()))
    monkeypatch.setattr(linux_setupd, "_restart_self", stand_in("_restart_self", False))
    return log


@pytest.fixture
def refused(monkeypatch):
    """Authorization is refused; returns the log of the requests."""
    asked = []

    async def deny(bus, action_id=auth.ACTION_ID):
        asked.append(action_id)
        raise DBusError(auth.ACCESS_DENIED, "not authorized")

    monkeypatch.setattr(auth, "require_authorization", deny)
    return asked


def _exported_methods(svc):
    return [m for m in ServiceInterface._get_methods(svc) if not m.disabled]


def _args(method):
    missing = sorted({t for t in method.in_signature if t not in SAMPLE_ARGS})
    assert not missing, f"{method.name}: SAMPLE_ARGS has no argument for the types {missing}"
    return [SAMPLE_ARGS[t] for t in method.in_signature]


async def _call(svc, method):
    """Call a method as the bus does; return the D-Bus error name, None for an answer."""
    try:
        result = method.fn(svc, *_args(method))
        if inspect.isawaitable(result):
            await result
    except DBusError as e:
        return e.type
    return None


def _contract_methods():
    return {m.get("name") for m in ET.parse(CONTRACT).getroot().iter("method")}


def test_the_rule_sees_every_method_of_the_contract():
    svc = linux_setupd.LinuxSetupService(bus=None)
    exported = {m.name for m in _exported_methods(svc)}
    assert _contract_methods() <= exported
    assert WITHOUT_AUTHORIZATION <= exported


def test_every_method_of_the_service_has_an_entry_in_the_table():
    svc = linux_setupd.LinuxSetupService(bus=None)
    assert sorted(m.name for m in _exported_methods(svc)) == sorted(ASKS_FOR)


def test_each_method_asks_for_the_action_of_its_entry_and_for_no_other(refused, started):
    svc = linux_setupd.LinuxSetupService(bus=None)

    async def run():
        asked = {}
        token = auth.current_sender.set(":1.42")
        try:
            for method in _exported_methods(svc):
                before = len(refused)
                await _call(svc, method)
                asked[method.name] = refused[before:]
        finally:
            auth.current_sender.reset(token)
        return asked

    asked = asyncio.run(run())
    assert asked == {name: [] if action is None else [action]
                     for name, action in ASKS_FOR.items()}


def test_every_method_but_version_is_refused_without_authorization(refused, started):
    svc = linux_setupd.LinuxSetupService(bus=None)
    methods = [m for m in _exported_methods(svc) if m.name not in WITHOUT_AUTHORIZATION]

    async def run():
        outcomes = {}
        token = auth.current_sender.set(":1.42")
        try:
            for method in methods:
                del started[:]
                asked_before = len(refused)
                error = await _call(svc, method)
                outcomes[method.name] = (len(refused) > asked_before, error, list(started))
        finally:
            auth.current_sender.reset(token)
        return outcomes

    outcomes = asyncio.run(run())
    assert set(outcomes) >= _contract_methods() - WITHOUT_AUTHORIZATION
    not_asked = sorted(name for name, (asked, _, _) in outcomes.items() if not asked)
    not_refused = sorted(name for name, (_, error, _) in outcomes.items()
                         if error != auth.ACCESS_DENIED)
    started_work = {name: work for name, (_, _, work) in outcomes.items() if work}
    assert not_asked == []
    assert not_refused == []
    assert started_work == {}


def test_version_answers_without_authorization(refused, started):
    svc = linux_setupd.LinuxSetupService(bus=None)

    async def run():
        token = auth.current_sender.set(":1.42")
        try:
            return svc.Version.__wrapped__(svc)
        finally:
            auth.current_sender.reset(token)

    assert asyncio.run(run()) == linux_setupd.VERSION
    assert refused == []
    assert started == []


def test_preview_returns_the_plan_once_read_is_granted(started, monkeypatch):
    asked = []

    async def grant(bus, action_id=auth.ACTION_ID):
        asked.append(action_id)
        return True

    monkeypatch.setattr(auth, "require_authorization", grant)
    svc = linux_setupd.LinuxSetupService(bus=None)

    async def run():
        token = auth.current_sender.set(":1.42")
        try:
            return json.loads(await svc.Preview.__wrapped__(svc, "desktop"))
        finally:
            auth.current_sender.reset(token)

    assert asyncio.run(run()) == PLAN
    assert asked == [READ]
    assert started == ["run_plan"]


def test_the_daemon_reads_its_table_from_one_place():
    assert linux_setupd.AUTHORIZATION == ASKS_FOR
