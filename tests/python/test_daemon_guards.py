"""The daemon keeps answering while a script runs, and runs one script of a
kind at a time.

A method that starts a script takes a guard after the authorization and
holds it until the method has ended, however it ends. Audit, Harden, Fix,
RestoreBackup and SetSettings share one guard; ProcessCheck, AideCheck,
ComplianceScan, ListBackups and Preview have one each. The script runs in a
worker thread, so the event loop answers other calls meanwhile. A call that
finds its guard taken ends at once with linux_setupd.IN_PROGRESS and starts
nothing. After a harden run the run guard stays taken until the daemon has
asked for its restart.

A method is started as dbus-next starts a coroutine method, as a task
(dbus_next/aio/message_bus.py, _make_method_handler: asyncio.ensure_future),
and Version is called as dbus-next calls a plain method, at once
(dbus_next/message_bus.py, _make_method_handler).

Each backend function the methods call is replaced by a gate that records
the call. Off the thread the test's event loop runs on, a closed gate blocks
until the test opens it. On that thread it returns at once, since blocking
there would stop the test itself: a method that runs its script on the event
loop has ended before the test gets to look. Every wait has a timeout, so a
wrong implementation fails instead of hanging.
"""

import asyncio
import json
import threading

import pytest
from dbus_next.errors import DBusError

from backend import auth
from backend import linux_setupd
from backend import settings

CALLER = ":1.42"
# Seconds; the upper bound of every wait in this file.
WAIT = 10.0

PLAN = {"mode": "plan", "profile": "desktop", "actions": []}

# Every backend function the daemon's methods call, with what its gate returns.
RESULTS = {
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

CALLS = {
    "Audit": lambda svc: svc.Audit.__wrapped__(svc, "desktop", True),
    "Harden": lambda svc: svc.Harden.__wrapped__(svc, "desktop"),
    "Fix": lambda svc: svc.Fix.__wrapped__(svc, "firewall.disabled"),
    "RestoreBackup": lambda svc: svc.RestoreBackup.__wrapped__(
        svc, "/var/backups/linux-setup/sshd_config_20261201_000000", "/etc/ssh/sshd_config"),
    "SetSettings": lambda svc: svc.SetSettings.__wrapped__(svc, "mail.recipient", '"root@localhost"'),
    "ProcessCheck": lambda svc: svc.ProcessCheck.__wrapped__(svc),
    "AideCheck": lambda svc: svc.AideCheck.__wrapped__(svc),
    "ComplianceScan": lambda svc: svc.ComplianceScan.__wrapped__(svc, "cis"),
    "ListBackups": lambda svc: svc.ListBackups.__wrapped__(svc),
    "Preview": lambda svc: svc.Preview.__wrapped__(svc, "desktop"),
    "GetLatest": lambda svc: svc.GetLatest.__wrapped__(svc),
    "GetSettings": lambda svc: svc.GetSettings.__wrapped__(svc),
    "ReadBackup": lambda svc: svc.ReadBackup.__wrapped__(svc, "sshd_config_20261201_000000"),
}

# The backend functions each method that starts a script calls, in order;
# the last one runs its script.
STARTS = {
    "Audit": ["run_provision"],
    "Harden": ["run_plan", "run_provision"],
    "Fix": ["run_provision"],
    "RestoreBackup": ["restore_backup"],
    "SetSettings": ["apply_system_setting"],
    "ProcessCheck": ["run_process_check"],
    "AideCheck": ["run_aide_check"],
    "ComplianceScan": ["run_compliance_scan"],
    "ListBackups": ["list_backups"],
    "Preview": ["run_plan"],
}

# The methods that share the run guard, and those with a guard of their own.
RUN_GUARD = ["Audit", "Harden", "Fix", "RestoreBackup", "SetSettings"]
OWN_GUARD = ["ProcessCheck", "AideCheck", "ComplianceScan", "ListBackups", "Preview"]
SCRIPT_METHODS = RUN_GUARD + OWN_GUARD
# The methods that start no script: they read stored state.
READERS = ["GetLatest", "GetSettings", "ReadBackup"]


def _pair(held, second):
    return pytest.param(held, second, id=f"{second}-while-{held}-runs")


# A second call while a call of the same guard runs.
SAME_GUARD = (
    [_pair("Audit", m) for m in RUN_GUARD]
    + [_pair(m, "Audit") for m in RUN_GUARD if m != "Audit"]
    + [_pair(m, m) for m in OWN_GUARD]
)

# A second call while a call of another guard runs: the run guard against each
# check, and each check against the next one.
OTHER_GUARD = (
    [_pair("Audit", m) for m in OWN_GUARD]
    + [_pair(m, "Audit") for m in OWN_GUARD]
    + [_pair(m, OWN_GUARD[(i + 1) % len(OWN_GUARD)]) for i, m in enumerate(OWN_GUARD)]
)


def _resolve(fut):
    if not fut.done():
        fut.set_result(None)


class Gate:
    """Stand-in for one backend function.

    Records each call in the shared log and in calls. Off the thread the
    test's event loop runs on, a closed gate blocks until the test opens it
    (at most WAIT); on that thread it returns at once. error, when set, is
    raised by the next call instead of returning.
    """

    def __init__(self, name, result, log, loop_thread):
        self.name = name
        self.result = result
        self.log = log
        self.loop_thread = loop_thread
        self.calls = []
        self.error = None
        self.opened = threading.Event()
        self.opened.set()
        self._waiters = []

    def close(self):
        self.opened.clear()

    def open(self):
        self.opened.set()

    def next_call(self):
        """A future of the running loop, done once the gate is called again."""
        fut = asyncio.get_running_loop().create_future()
        self._waiters.append(fut)
        return fut

    def __call__(self, *args, **kwargs):
        self.log.append(self.name)
        self.calls.append(args)
        waiters, self._waiters = self._waiters, []
        for fut in waiters:
            fut.get_loop().call_soon_threadsafe(_resolve, fut)
        if threading.get_ident() != self.loop_thread:
            self.opened.wait(WAIT)
        error, self.error = self.error, None
        if error is not None:
            raise error
        return self.result


class Gates(dict):
    """The gates by function name, and the log of the calls they got."""

    def __init__(self, loop_thread):
        super().__init__()
        self.log = []
        for name, result in RESULTS.items():
            self[name] = Gate(name, result, self.log, loop_thread)

    def open_all(self):
        for gate in self.values():
            gate.open()


class Restarts:
    """Stand-in for linux_setupd._restart_self: asks systemd for nothing.

    Records, for each request, the modes of the run_provision calls made
    before it, and answers False, as the daemon does when it is not root.
    """

    def __init__(self, gates):
        self.gates = gates
        self.asked_after = []
        self._waiters = []

    def __call__(self):
        self.asked_after.append([args[0] for args in self.gates["run_provision"].calls])
        waiters, self._waiters = self._waiters, []
        for fut in waiters:
            _resolve(fut)
        return False

    async def asked(self):
        """Return once a restart has been asked for (at most WAIT)."""
        if self.asked_after:
            return
        fut = asyncio.get_running_loop().create_future()
        self._waiters.append(fut)
        async with asyncio.timeout(WAIT):
            await fut


class _Store:
    """Stand-in for the system settings store."""

    def as_dict(self):
        return {}

    def set(self, key, value):
        pass

    def save(self):
        pass


@pytest.fixture
def gates(monkeypatch):
    gates = Gates(threading.get_ident())
    for name, gate in gates.items():
        monkeypatch.setattr(linux_setupd, name, gate)
    monkeypatch.setattr(settings, "system_store", _Store)
    yield gates
    # A test that failed half way leaves no worker waiting.
    gates.open_all()


@pytest.fixture
def restarts(monkeypatch, gates):
    stand_in = Restarts(gates)
    monkeypatch.setattr(linux_setupd, "_restart_self", stand_in)
    # The restart is asked for as soon as the event loop turns.
    monkeypatch.setattr(linux_setupd, "RESTART_DELAY_SEC", 0)
    return stand_in


@pytest.fixture
def svc(monkeypatch, gates, restarts):
    async def allow(bus, action_id=auth.ACTION_ID):
        return True

    monkeypatch.setattr(auth, "require_authorization", allow)
    return linux_setupd.LinuxSetupService(bus=None)


def as_caller(test):
    """Run the coroutine function test on a new event loop as CALLER."""
    async def run():
        token = auth.current_sender.set(CALLER)
        try:
            return await test()
        finally:
            auth.current_sender.reset(token)

    return asyncio.run(run())


async def prepare(svc, method):
    """What a call needs first: Harden applies only a plan the caller previewed."""
    if method == "Harden":
        await svc.Preview.__wrapped__(svc, "desktop")


async def outcome(svc, method):
    """How a call ends: "ran" when it answers, else the D-Bus error name it
    ends with, else the name of its exception. Runs in the test's own task."""
    try:
        async with asyncio.timeout(WAIT):
            await CALLS[method](svc)
    except DBusError as e:
        return e.type
    except Exception as e:
        return type(e).__name__
    return "ran"


async def hold(svc, gates, method, at=None):
    """Start a call of method as a task and hold it at a gate.

    at names the gate, by default the one of the method's script. Returns the
    task once the call has entered the gate, or once it has ended: a call
    that runs its script on the event loop ends before the test gets back.
    """
    await prepare(svc, method)
    gate = gates[at or STARTS[method][-1]]
    gate.close()
    entered = gate.next_call()
    task = asyncio.ensure_future(CALLS[method](svc))
    await asyncio.wait({task, entered}, timeout=WAIT, return_when=asyncio.FIRST_COMPLETED)
    assert task.done() or entered.done(), f"{method} neither reached its gate nor ended"
    return task


async def finish(gates, task):
    """Open every gate and return the reply of the held call."""
    gates.open_all()
    async with asyncio.timeout(WAIT):
        return await task


# --- the daemon answers while a script runs -----------------------------------

@pytest.mark.parametrize("method", SCRIPT_METHODS)
def test_version_is_answered_while_a_script_runs(svc, gates, method):
    async def run():
        first = await hold(svc, gates, method)
        try:
            version = svc.Version.__wrapped__(svc)
            first_ended = first.done()
        finally:
            await finish(gates, first)
        return version, first_ended

    version, first_ended = as_caller(run)
    assert version == linux_setupd.VERSION
    assert first_ended is True  # PIN: the fix answers while the script still runs


@pytest.mark.parametrize("reader", READERS)
def test_a_method_that_starts_no_script_answers_while_a_script_runs(svc, gates, reader):
    async def run():
        first = await hold(svc, gates, "Audit")
        try:
            result = await outcome(svc, reader)
            first_ended = first.done()
        finally:
            await finish(gates, first)
        return result, first_ended

    result, first_ended = as_caller(run)
    assert result == "ran"
    assert first_ended is True  # PIN: the fix answers while the script still runs


# --- one call of a guard at a time ---------------------------------------------

@pytest.mark.parametrize("held, second", SAME_GUARD)
def test_a_call_whose_guard_is_taken_ends_with_in_progress_and_starts_nothing(
        svc, gates, held, second):
    async def run():
        first = await hold(svc, gates, held)
        try:
            first_ended = first.done()
            await prepare(svc, second)
            mark = len(gates.log)
            result = await outcome(svc, second)
            started = gates.log[mark:]
        finally:
            await finish(gates, first)
        return first_ended, result, started

    first_ended, result, started = as_caller(run)
    assert first_ended is True  # PIN: the fix still runs the first call here
    assert result == "ran"  # PIN: the fix ends the call with IN_PROGRESS
    assert started == STARTS[second]  # PIN: the fix starts nothing


@pytest.mark.parametrize("held, second", OTHER_GUARD)
def test_a_call_of_another_guard_runs_while_a_script_runs(svc, gates, held, second):
    async def run():
        first = await hold(svc, gates, held)
        try:
            await prepare(svc, second)
            mark = len(gates.log)
            result = await outcome(svc, second)
            started = gates.log[mark:]
            first_ended = first.done()
        finally:
            await finish(gates, first)
        return result, started, first_ended

    result, started, first_ended = as_caller(run)
    assert result == "ran"
    assert started == STARTS[second]
    assert first_ended is True  # PIN: the fix answers while the first script still runs


# --- a guard is released however its call ends -----------------------------------

@pytest.mark.parametrize("method", [m for m in SCRIPT_METHODS if m != "Harden"])
def test_the_next_call_runs_once_the_first_has_ended(svc, gates, method):
    # Harden keeps the run guard until the restart; see the restart test below.
    async def run():
        first = await hold(svc, gates, method)
        await finish(gates, first)
        return await outcome(svc, method)

    assert as_caller(run) == "ran"
    assert gates.log.count(STARTS[method][-1]) == 2


# SetSettings turns any failure of applying the value into its own error.
FAILED_WITH = {"SetSettings": "org.astrapi.LinuxSetup1.Error.ApplyFailed"}


@pytest.mark.parametrize("method", SCRIPT_METHODS)
def test_a_script_that_raises_releases_its_guard(svc, gates, method):
    gates[STARTS[method][-1]].error = RuntimeError("the script stand-in failed")

    async def run():
        await prepare(svc, method)
        first = await outcome(svc, method)
        await prepare(svc, method)
        second = await outcome(svc, method)
        return first, second

    first, second = as_caller(run)
    assert first == FAILED_WITH.get(method, "RuntimeError")
    assert second == "ran"


# --- Harden ------------------------------------------------------------------------

@pytest.mark.parametrize("at", [
    pytest.param("run_plan", id="second-while-the-first-computes-its-plan"),
    pytest.param("run_provision", id="second-while-the-first-runs-its-script"),
])
def test_of_two_harden_calls_after_one_preview_one_runs_the_script(svc, gates, at):
    async def run():
        first = await hold(svc, gates, "Harden", at=at)
        try:
            second = await outcome(svc, "Harden")
        finally:
            reply = await finish(gates, first)
        return json.loads(reply), second

    reply, second = as_caller(run)
    assert reply["ok"] is True
    assert second == linux_setupd.PLAN_CHANGED  # PIN: the fix ends it with IN_PROGRESS
    assert [args[0] for args in gates["run_provision"].calls] == ["harden"]


def test_no_run_starts_between_a_harden_and_the_restart_it_asks_for(svc, gates, restarts):
    # RESTART_DELAY_SEC is 0 here: the restart is asked for at the next turn
    # of the event loop, and outcome() calls the method without yielding to it
    # before the guard is looked at.
    async def run():
        await prepare(svc, "Harden")
        harden = await outcome(svc, "Harden")
        before_the_restart = await outcome(svc, "Audit")
        await restarts.asked()
        after_the_restart = await outcome(svc, "Audit")
        return harden, before_the_restart, after_the_restart

    harden, before_the_restart, after_the_restart = as_caller(run)
    assert harden == "ran"
    assert before_the_restart == "ran"  # PIN: the fix ends it with IN_PROGRESS
    assert after_the_restart == "ran"
    runs = [args[0] for args in gates["run_provision"].calls]
    assert runs == ["harden", "audit", "audit"]  # PIN: the fix runs one audit
    assert restarts.asked_after == [["harden", "audit"]]  # PIN: the fix asks after the harden run
