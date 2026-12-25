"""A run's output reaches its caller while the run goes on (issue #221).

The daemon's method RunOutput answers the connection that started a run with
what the run has written to its log from an offset on, together with the
run's id, its action, the time of its start and whether it still runs. Every
other connection gets the answer of a caller without a run, so it cannot
tell whether somebody else's run is in progress. RunOutput asks polkit for
nothing.

backend/storage/runs.py reads the log (read_log_from); run_provision names
the run's log to its caller as soon as the log exists (on_log). The process
check, the AIDE check, the compliance scan, the preview and the restore
write no log: their output is handed over as it arrives (services.feeding)
into a bounded buffer in memory (runs.OutputBuffer), and the documents they
return and their timeouts stay as they were. The
daemon's methods are called as dbus-next calls them, without a bus, as in
test_daemon_guards.py; the caller is set through auth.current_sender, which
the bus sets from the message (backend/auth.py, AuthMessageBus). Every wait
has a timeout, so a wrong implementation fails instead of hanging.
"""

import asyncio
import json
import os
import pathlib
import subprocess
import threading
import time
from types import SimpleNamespace

import pytest
from dbus_next.errors import DBusError

from backend import auth
from backend import linux_setupd
from backend import services as backend
from backend.storage import reports as report_store, runs as run_files, state as state_store

CALLER = ":1.42"
OTHER = ":1.43"
# Seconds; the upper bound of every wait in this file.
WAIT = 10.0

# What RunOutput answers a caller without a run, and every caller but the
# one that started the run.
NO_RUN = {"run": None, "action": None, "started": None, "running": False,
          "offset": 0, "text": ""}

PLAN = {"mode": "plan", "profile": "desktop", "actions": []}


# --- reading a run's log from an offset on (backend/storage/runs.py) ----------

def _log(tmp_path, data):
    path = tmp_path / "run.log"
    path.write_bytes(data)
    return str(path)


def _read_all(log, ended=True):
    """Every piece read_log_from returns from offset 0 on, and the last offset."""
    pieces, offset = [], 0
    for _ in range(1000):
        text, after = run_files.read_log_from(log, offset, ended=ended)
        if not text:
            return pieces, offset
        assert after > offset
        pieces.append(text)
        offset = after
    raise AssertionError("read_log_from did not reach the end of the log")


def test_the_log_is_read_from_the_offset_on(tmp_path):
    log = _log(tmp_path, b"one\ntwo\n")
    assert run_files.read_log_from(log, 0) == ("one\ntwo\n", 8)
    assert run_files.read_log_from(log, 4) == ("two\n", 8)
    assert run_files.read_log_from(log, 8) == ("", 8)


def test_an_unfinished_line_waits_for_its_end_while_the_run_goes_on(tmp_path):
    log = _log(tmp_path, b"one\ntw")
    assert run_files.read_log_from(log, 0) == ("one\n", 4)
    assert run_files.read_log_from(log, 4) == ("", 4)
    # Once the run has ended the log is complete: its last line comes too.
    assert run_files.read_log_from(log, 4, ended=True) == ("tw", 6)


def test_one_read_returns_at_most_the_bound_and_ends_at_a_line_end(tmp_path):
    assert run_files.LOG_PIECE_BYTES == 64 * 1024
    data = b"".join(b"line %05d %s\n" % (i, b"x" * 80) for i in range(3000))
    assert len(data) > 3 * run_files.LOG_PIECE_BYTES
    log = _log(tmp_path, data)
    for ended in (False, True):
        pieces, offset = _read_all(log, ended=ended)
        assert len(pieces) > 3
        assert all(len(p.encode("utf-8")) <= run_files.LOG_PIECE_BYTES for p in pieces)
        assert all(p.endswith("\n") for p in pieces)
        assert "".join(pieces).encode("utf-8") == data
        assert offset == len(data)


def test_a_line_longer_than_the_bound_is_cut_between_two_characters(tmp_path):
    # "a" moves every two-byte "ä" by one byte, so the bound falls inside one.
    text = "a" + "ä" * run_files.LOG_PIECE_BYTES + "\n"
    log = _log(tmp_path, text.encode("utf-8"))
    first, after = run_files.read_log_from(log, 0)
    assert after == run_files.LOG_PIECE_BYTES - 1
    assert first == "a" + "ä" * ((run_files.LOG_PIECE_BYTES - 2) // 2)
    pieces, offset = _read_all(log)
    assert "".join(pieces) == text
    assert "\ufffd" not in "".join(pieces)
    assert offset == len(text.encode("utf-8"))


def test_bytes_that_are_no_utf8_are_replaced(tmp_path):
    data = b"ok \xff\xfe end\n"
    log = _log(tmp_path, data)
    assert run_files.read_log_from(log, 0) == ("ok \ufffd\ufffd end\n", len(data))


def test_an_offset_beyond_the_end_gives_no_text(tmp_path):
    log = _log(tmp_path, b"one\n")
    assert run_files.read_log_from(log, 100) == ("", 100)
    # The largest offset a D-Bus uint64 carries.
    assert run_files.read_log_from(log, 2**64 - 1) == ("", 2**64 - 1)


@pytest.mark.parametrize("name", ["missing.log", "."], ids=["missing", "a-directory"])
def test_a_log_that_cannot_be_read_gives_no_text_and_no_error(tmp_path, name):
    assert run_files.read_log_from(str(tmp_path / name), 0) == ("", 0)


# --- run_provision names the run's log (backend/services.py) --------------------

def _isolate(monkeypatch, tmp_path):
    """Every file run_provision writes goes below tmp_path."""
    monkeypatch.setattr(run_files, "LOG_BASE", str(tmp_path / "log"))
    monkeypatch.setattr(report_store, "REPORT_DIR", str(tmp_path / "reports"))
    monkeypatch.setattr(state_store, "STATE_DIR", str(tmp_path / "state"))
    monkeypatch.setattr(backend, "_report_path", lambda: str(tmp_path / "latest.md"))


def test_run_provision_names_the_log_before_the_script_starts(monkeypatch, tmp_path):
    _isolate(monkeypatch, tmp_path)
    named = []
    at_start = {}

    def fake_run(cmd, **kwargs):
        at_start["named"] = list(named)
        at_start["stdout"] = kwargs["stdout"].name
        return SimpleNamespace(returncode=0)

    monkeypatch.setattr(backend.subprocess, "run", fake_run)
    ok, meta = backend.run_provision("audit", on_log=named.append)
    assert at_start == {"named": [meta["artifacts"]["log"]], "stdout": meta["artifacts"]["log"]}
    assert named == [meta["artifacts"]["log"]]


# --- the daemon's RunOutput ---------------------------------------------------

def _output(svc, offset, caller=CALLER):
    """RunOutput as the bus calls it for caller, its document parsed."""
    token = auth.current_sender.set(caller)
    try:
        return json.loads(svc.RunOutput.__wrapped__(svc, offset))
    finally:
        auth.current_sender.reset(token)


async def _until(svc, done, offset=0):
    """Ask RunOutput until done(document) holds; return that document."""
    loop = asyncio.get_running_loop()
    deadline = loop.time() + WAIT
    while True:
        doc = _output(svc, offset)
        if done(doc):
            return doc
        assert loop.time() < deadline, f"RunOutput never answered as expected: {doc}"
        await asyncio.sleep(0.02)


def as_caller(test, caller=CALLER):
    """Run the coroutine function test on a new event loop as caller."""
    async def run():
        token = auth.current_sender.set(caller)
        try:
            return await test()
        finally:
            auth.current_sender.reset(token)

    return asyncio.run(run())


@pytest.fixture
def asked(monkeypatch):
    """Authorization is granted; returns the log of the requests."""
    requests = []

    async def allow(bus, action_id=None):
        requests.append(action_id)
        return True

    monkeypatch.setattr(auth, "require_authorization", allow)
    return requests


@pytest.fixture
def no_restart(monkeypatch):
    monkeypatch.setattr(linux_setupd, "_restart_self", lambda: False)
    monkeypatch.setattr(linux_setupd, "RESTART_DELAY_SEC", 0)


class Provision:
    """Stand-in for run_provision: writes a run's log in two pieces.

    Each call creates its log below log_dir, names it through on_log, writes
    the first piece, waits until the test sets go (at most WAIT) and writes
    the second piece. held is set once the first piece is in the log.
    """

    def __init__(self, log_dir, first=b"one\n", second=b"two\n"):
        self.log_dir = log_dir
        self.first = first
        self.second = second
        self.held = threading.Event()
        self.go = threading.Event()
        self.go.set()
        self.modes = []

    def __call__(self, mode, profile="", quick=False, extra_env=None, on_log=None):
        self.modes.append(mode)
        path = self.log_dir / f"run-{len(self.modes)}.log"
        with open(path, "wb") as log:
            if on_log is not None:
                on_log(str(path))
            log.write(self.first)
            log.flush()
            self.held.set()
            self.go.wait(WAIT)
            log.write(self.second)
        output = (self.first + self.second).decode("utf-8", errors="replace")
        return True, {"ok": True, "mode": mode, "returncode": 0, "findings": [], "output": output}


class PlanGate:
    """Stand-in for run_plan: returns PLAN, and blocks while closed (at most WAIT)."""

    def __init__(self):
        self.opened = threading.Event()
        self.opened.set()
        self.entered = threading.Event()

    def __call__(self, profile="desktop", extra_env=None):
        self.entered.set()
        self.opened.wait(WAIT)
        return PLAN


@pytest.fixture
def provision(monkeypatch, tmp_path, asked, no_restart):
    stand_in = Provision(tmp_path)
    monkeypatch.setattr(linux_setupd, "run_provision", stand_in)
    yield stand_in
    # A test that failed half way leaves no worker waiting.
    stand_in.go.set()


@pytest.fixture
def plan(monkeypatch):
    stand_in = PlanGate()
    monkeypatch.setattr(linux_setupd, "run_plan", stand_in)
    yield stand_in
    stand_in.opened.set()


@pytest.fixture
def svc(provision, plan):
    return linux_setupd.LinuxSetupService(bus=None)


async def _wait_for(event):
    """Wait, without blocking the event loop, until a threading.Event is set."""
    assert await asyncio.get_running_loop().run_in_executor(None, event.wait, WAIT)


async def _start(svc, method):
    """Start a call of Audit, Harden or Fix as a task (Harden after its preview)."""
    if method == "Harden":
        await svc.Preview.__wrapped__(svc, "desktop")
        return asyncio.ensure_future(svc.Harden.__wrapped__(svc, "desktop"))
    if method == "Fix":
        return asyncio.ensure_future(svc.Fix.__wrapped__(svc, "firewall.disabled"))
    return asyncio.ensure_future(svc.Audit.__wrapped__(svc, "desktop", True))


async def _held(svc, provision, method="Audit"):
    """Start a call whose run stops after its first piece; return its task."""
    provision.held.clear()
    provision.go.clear()
    task = await _start(svc, method)
    await _wait_for(provision.held)
    return task


async def _finish(provision, task):
    provision.go.set()
    return json.loads(await asyncio.wait_for(task, WAIT))


SCRIPT = """#!/bin/sh
printf '== piece one\\n'
i=0
while [ ! -e '{gate}' ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done
printf '== piece two\\n'
"""


def test_the_caller_reads_the_output_of_its_run_while_the_run_goes_on(
        monkeypatch, tmp_path, asked, no_restart):
    """The proof of issue #221, end to end through run_provision and a script.

    The script writes its first piece, waits until the test creates the gate
    file, and writes its second piece. While it waits, its caller reads the
    first piece and nothing of the second; another caller reads nothing.
    """
    _isolate(monkeypatch, tmp_path)
    gate = tmp_path / "gate"
    script = tmp_path / "scripts" / "provision-security.sh"
    script.parent.mkdir()
    script.write_text(SCRIPT.format(gate=gate), encoding="utf-8")
    monkeypatch.setattr(backend, "__file__", str(tmp_path / "backend" / "services.py"))
    svc = linux_setupd.LinuxSetupService(bus=None)

    async def run():
        audit = asyncio.ensure_future(svc.Audit.__wrapped__(svc, "desktop", True))
        try:
            first = await _until(svc, lambda doc: "piece one" in doc["text"])
            other = _output(svc, 0, caller=OTHER)
        finally:
            gate.touch()
        reply = json.loads(await asyncio.wait_for(audit, WAIT))
        second = _output(svc, first["offset"])
        return first, other, reply, second

    first, other, reply, second = as_caller(run)
    assert first["running"] is True
    assert first["action"] == "audit"
    assert first["text"] == "== piece one\n"
    assert other == NO_RUN
    assert second["run"] == first["run"]
    assert second["running"] is False
    assert second["text"] == "== piece two\n"
    assert second["offset"] == len(b"== piece one\n== piece two\n")
    assert "piece two" in reply["output"]


def test_a_caller_without_a_run_gets_no_run(svc):
    assert _output(svc, 0) == NO_RUN
    assert _output(svc, 5) == NO_RUN


def test_another_caller_cannot_tell_that_a_run_is_in_progress(svc, provision):
    async def run():
        before = _output(svc, 0, caller=OTHER)
        task = await _held(svc, provision)
        try:
            mine = _output(svc, 0)
            during = [_output(svc, offset, caller=OTHER) for offset in (0, 4, 100)]
        finally:
            await _finish(provision, task)
        after = _output(svc, 0, caller=OTHER)
        return before, mine, during, after

    before, mine, during, after = as_caller(run)
    assert mine["running"] is True and mine["text"] == "one\n"
    assert before == NO_RUN
    assert during == [NO_RUN, NO_RUN, NO_RUN]
    assert after == NO_RUN


def test_the_offset_moves_with_what_was_read(svc, provision):
    async def run():
        task = await _held(svc, provision)
        try:
            docs = [_output(svc, 0), _output(svc, 4)]
        finally:
            await _finish(provision, task)
        docs += [_output(svc, 4), _output(svc, 8)]
        return docs

    first, nothing_yet, second, nothing_more = as_caller(run)
    assert (first["text"], first["offset"], first["running"]) == ("one\n", 4, True)
    assert (nothing_yet["text"], nothing_yet["offset"], nothing_yet["running"]) == ("", 4, True)
    assert (second["text"], second["offset"], second["running"]) == ("two\n", 8, False)
    assert (nothing_more["text"], nothing_more["offset"], nothing_more["running"]) == ("", 8, False)
    assert len({d["run"] for d in (first, nothing_yet, second, nothing_more)}) == 1


def test_one_answer_carries_at_most_the_bound(svc, provision):
    line = b"y" * 99 + b"\n"
    provision.first = line * (2 * run_files.LOG_PIECE_BYTES // len(line))

    async def run():
        task = await _held(svc, provision)
        try:
            return _output(svc, 0)
        finally:
            await _finish(provision, task)

    doc = as_caller(run)
    assert 0 < len(doc["text"].encode("utf-8")) <= run_files.LOG_PIECE_BYTES
    assert doc["offset"] == len(doc["text"].encode("utf-8"))


def test_a_line_with_bytes_that_are_no_utf8_reaches_the_caller_replaced(svc, provision):
    provision.first = b"ok \xff\n"

    async def run():
        task = await _held(svc, provision)
        try:
            return _output(svc, 0)
        finally:
            await _finish(provision, task)

    doc = as_caller(run)
    assert doc["text"] == "ok \ufffd\n"
    assert doc["offset"] == 5


@pytest.mark.parametrize("method, action", [("Audit", "audit"), ("Harden", "harden"), ("Fix", "fix")])
def test_each_method_that_runs_provision_keeps_a_record_of_its_run(svc, provision, method, action):
    async def run():
        task = await _held(svc, provision, method)
        try:
            return _output(svc, 0)
        finally:
            await _finish(provision, task)

    doc = as_caller(run)
    assert doc["action"] == action
    assert doc["running"] is True
    assert doc["text"] == "one\n"
    assert isinstance(doc["run"], str) and doc["run"]
    assert isinstance(doc["started"], str) and doc["started"]


def test_harden_is_running_while_it_computes_its_plan(svc, provision, plan):
    async def run():
        await svc.Preview.__wrapped__(svc, "desktop")
        plan.opened.clear()
        plan.entered.clear()
        task = asyncio.ensure_future(svc.Harden.__wrapped__(svc, "desktop"))
        try:
            await _wait_for(plan.entered)
            return _output(svc, 0)
        finally:
            plan.opened.set()
            await asyncio.wait_for(task, WAIT)

    doc = as_caller(run)
    assert doc["action"] == "harden"
    assert doc["running"] is True
    assert (doc["text"], doc["offset"]) == ("", 0)
    assert provision.modes == ["harden"]


def test_the_record_stays_after_the_run_until_the_callers_next_run(svc, provision):
    async def run():
        first = await _held(svc, provision, "Audit")
        await _finish(provision, first)
        ended = _output(svc, 0)
        provision.first, provision.second = b"fix one\n", b"fix two\n"
        second = await _held(svc, provision, "Fix")
        try:
            next_run = _output(svc, 0)
        finally:
            await _finish(provision, second)
        return ended, next_run

    ended, next_run = as_caller(run)
    assert (ended["action"], ended["running"], ended["text"]) == ("audit", False, "one\ntwo\n")
    assert next_run["run"] != ended["run"]
    assert (next_run["action"], next_run["running"], next_run["text"]) == ("fix", True, "fix one\n")


def test_the_store_of_records_is_bounded(svc, provision, monkeypatch):
    monkeypatch.setattr(linux_setupd, "RUNS_KEPT", 2)
    callers = [":1.1", ":1.2", ":1.3"]
    for caller in callers:
        as_caller(lambda: _start_and_end(svc), caller=caller)
    docs = {caller: _output(svc, 0, caller=caller) for caller in callers}
    assert docs[":1.1"] == NO_RUN
    assert docs[":1.2"]["text"] == "one\ntwo\n"
    assert docs[":1.3"]["text"] == "one\ntwo\n"


async def _start_and_end(svc):
    return await asyncio.wait_for(await _start(svc, "Audit"), WAIT)


def test_run_output_asks_for_no_authorization(svc, provision, asked):
    async def run():
        task = await _held(svc, provision)
        try:
            asked_by_the_run = list(asked)
            for offset in (0, 4, 8):
                _output(svc, offset)
                _output(svc, offset, caller=OTHER)
        finally:
            await _finish(provision, task)
        _output(svc, 0)
        return asked_by_the_run

    asked_by_the_run = as_caller(run)
    assert len(asked_by_the_run) == 1
    assert asked == asked_by_the_run


def test_run_output_answers_when_every_authorization_is_refused(monkeypatch):
    refused = []

    async def deny(bus, action_id=None):
        refused.append(action_id)
        raise DBusError(auth.ACCESS_DENIED, "not authorized")

    monkeypatch.setattr(auth, "require_authorization", deny)
    svc = linux_setupd.LinuxSetupService(bus=None)
    assert _output(svc, 0) == NO_RUN
    assert refused == []


def test_a_call_without_a_sender_gets_no_run(svc):
    assert json.loads(svc.RunOutput.__wrapped__(svc, 0)) == NO_RUN


# --- the output of a run without a log, kept in memory (runs.OutputBuffer) -----

def _buffer(*pieces, limit=None):
    buffer = run_files.OutputBuffer() if limit is None else run_files.OutputBuffer(limit)
    for piece in pieces:
        buffer.write(piece)
    return buffer


def _read_buffer(buffer, ended=True):
    """Every piece read_from returns from offset 0 on, and the last offset."""
    pieces, offset = [], 0
    for _ in range(1000):
        text, after = buffer.read_from(offset, ended=ended)
        if not text:
            return pieces, offset
        assert after > offset
        pieces.append(text)
        offset = after
    raise AssertionError("read_from did not reach the end of the output")


def test_the_buffer_is_read_from_the_offset_on():
    buffer = _buffer(b"one\n", b"tw")
    assert buffer.read_from(0) == ("one\n", 4)
    assert buffer.read_from(4) == ("", 4)
    # Once the run has ended its output is complete: the last line comes too.
    assert buffer.read_from(4, ended=True) == ("tw", 6)
    buffer.write(b"o\n")
    assert buffer.read_from(4) == ("two\n", 8)


def test_one_read_of_the_buffer_returns_at_most_the_bound_and_ends_at_a_line_end():
    data = b"".join(b"line %05d %s\n" % (i, b"x" * 80) for i in range(3000))
    buffer = _buffer(*[data[i:i + 1000] for i in range(0, len(data), 1000)],
                     limit=2 * len(data))
    for ended in (False, True):
        pieces, offset = _read_buffer(buffer, ended=ended)
        assert len(pieces) > 3
        assert all(len(p.encode("utf-8")) <= run_files.LOG_PIECE_BYTES for p in pieces)
        assert all(p.endswith("\n") for p in pieces)
        assert "".join(pieces).encode("utf-8") == data
        assert offset == len(data)


def test_the_buffer_keeps_at_most_its_bound_and_drops_whole_lines_first():
    assert run_files.OUTPUT_KEPT_BYTES == 256 * 1024
    line_length = 91
    data = b"".join(b"line %05d %s\n" % (i, b"x" * 79) for i in range(4000))
    assert len(data) == 4000 * line_length > run_files.OUTPUT_KEPT_BYTES
    buffer = _buffer(*[data[i:i + 4096] for i in range(0, len(data), 4096)])
    pieces, offset = _read_buffer(buffer)
    kept = "".join(pieces).encode("utf-8")
    # The offsets count every byte the run wrote, also those dropped.
    assert offset == len(data)
    assert data.endswith(kept)
    assert run_files.OUTPUT_KEPT_BYTES - line_length < len(kept) <= run_files.OUTPUT_KEPT_BYTES
    assert kept.startswith(b"line ")
    # A caller that has read less than what was dropped goes on at the first line kept.
    assert buffer.read_from(0)[0].startswith("line ")


def test_a_line_longer_than_the_buffer_is_cut_between_two_characters():
    buffer = _buffer("a".encode("utf-8"), ("ä" * 20).encode("utf-8"), limit=11)
    pieces, offset = _read_buffer(buffer)
    text = "".join(pieces)
    assert offset == 41
    assert text and set(text) == {"ä"}
    assert len(text.encode("utf-8")) <= 11


def test_bytes_in_the_buffer_that_are_no_utf8_are_replaced():
    data = b"ok \xff\xfe end\n"
    buffer = _buffer(data)
    assert buffer.read_from(0) == ("ok \ufffd\ufffd end\n", len(data))


def test_an_offset_beyond_the_end_of_the_buffer_gives_no_text():
    buffer = _buffer(b"one\n")
    assert buffer.read_from(100) == ("", 100)
    assert buffer.read_from(2**64 - 1) == ("", 2**64 - 1)
    assert run_files.OutputBuffer().read_from(0) == ("", 0)


# --- the checks hand their output over while they run (backend/services.py) ----

# What each function of the services runs: its script below scripts/ and how
# it is called. The documents they return and their timeouts stay as they were.
CHECKS = {
    "plan": ("provision-security.sh", lambda: backend.run_plan("desktop"), 120),
    "process-check": ("verify-processes.sh", lambda: backend.run_process_check(), 120),
    "aide-check": ("check-aide.sh", lambda: backend.run_aide_check(), 600),
    "compliance-scan": ("compliance-scan.sh", lambda: backend.run_compliance_scan("cis"), 600),
    "restore": ("rollback.sh", lambda: backend.restore_backup("sshd_config.bak", "/etc/ssh/sshd_config"), 120),
}

REPORT_JSON = '{"mode": "plan", "profile": "desktop", "actions": [], "findings": []}'

# A stand-in for each script: it writes its report where the services ask for
# it (after --json-out, or LS_PLAN_OUT for the plan) and then runs BODY.
CHECK_SCRIPT = """#!/bin/bash
out="${LS_PLAN_OUT:-}"
while [ $# -gt 0 ]; do
  if [ "$1" = --json-out ]; then out="$2"; fi
  shift
done
if [ -n "$out" ]; then printf '%s\\n' 'REPORT' > "$out"; fi
BODY
"""


def _check_scripts(monkeypatch, tmp_path, body):
    """Every script of CHECKS below tmp_path/scripts runs body; the services find them there."""
    scripts = tmp_path / "scripts"
    scripts.mkdir(exist_ok=True)
    for script, _, _ in CHECKS.values():
        (scripts / script).write_text(
            CHECK_SCRIPT.replace("REPORT", REPORT_JSON).replace("BODY", body), encoding="utf-8")
    monkeypatch.setattr(backend, "__file__", str(tmp_path / "backend" / "services.py"))


def _fed(call):
    """Call call() with the output handed to a list; return (its result, the bytes handed over)."""
    got = []
    return backend.feeding(got.append, call), got


@pytest.mark.parametrize("name", sorted(CHECKS))
@pytest.mark.parametrize("body", [
    "printf 'one\\r\\n'\nprintf 'two\\rthree \\303\\244\\n'\nprintf 'warning\\n' >&2\nexit 0",
    "printf 'one\\n'\nprintf 'failed\\n' >&2\nexit 3",
    "printf 'bad \\377 byte\\n'\nexit 0",
    "printf 'no newline at the end'\nexit 0",
], ids=["newlines-and-stderr", "failure", "no-utf8", "unfinished-line"])
def test_a_check_returns_the_same_document_when_its_output_is_handed_over(
        monkeypatch, tmp_path, name, body):
    _check_scripts(monkeypatch, tmp_path, body)
    _, call, _ = CHECKS[name]
    before = call()
    after, got = _fed(call)
    assert after == before


def test_a_check_hands_over_stdout_and_stderr_as_they_are(monkeypatch, tmp_path):
    _check_scripts(monkeypatch, tmp_path,
                   "printf 'one\\r\\n'\nprintf 'warning\\n' >&2\nprintf 'two \\377\\n'")
    _, got = _fed(CHECKS["process-check"][1])
    handed = b"".join(got)
    assert sorted(handed.split(b"\n")) == sorted(b"one\r\nwarning\ntwo \xff\n".split(b"\n"))


@pytest.mark.parametrize("name", sorted(CHECKS))
def test_a_check_hands_its_output_over_while_it_runs(monkeypatch, tmp_path, name):
    gate = tmp_path / "gate"
    _check_scripts(monkeypatch, tmp_path, (
        "printf 'first\\n'\n"
        f"i=0; while [ ! -e '{gate}' ] && [ \"$i\" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done\n"
        "printf 'second\\n'"))
    _, call, _ = CHECKS[name]
    got = []
    first_seen = threading.Event()

    def sink(data):
        got.append(data)
        if b"first\n" in b"".join(got):
            first_seen.set()

    result = {}
    worker = threading.Thread(target=lambda: result.update(doc=backend.feeding(sink, call)))
    worker.start()
    try:
        assert first_seen.wait(WAIT), "the first line did not arrive while the check ran"
        assert worker.is_alive()
        assert b"second" not in b"".join(got)
    finally:
        gate.touch()
        worker.join(WAIT)
    assert not worker.is_alive()
    assert b"".join(got) == b"first\nsecond\n"
    doc = result["doc"]
    if name == "plan":
        assert doc == json.loads(REPORT_JSON)
    else:
        assert doc["output"] == "first\nsecond\n"


def test_without_a_sink_the_checks_call_subprocess_run_as_before(monkeypatch, tmp_path):
    _check_scripts(monkeypatch, tmp_path, "exit 0")
    seen = {}

    def fake_run(cmd, **kwargs):
        seen[pathlib.Path(cmd[1]).name] = kwargs
        raise RuntimeError("stop")

    monkeypatch.setattr(backend.subprocess, "run", fake_run)
    for name, (script, call, timeout) in CHECKS.items():
        call()
        kwargs = dict(seen[script])
        if name == "plan":
            assert kwargs.pop("env")["LS_PLAN_OUT"]
        assert kwargs == {"capture_output": True, "text": True, "timeout": timeout}, name


def test_with_a_sink_the_checks_keep_their_timeouts(monkeypatch, tmp_path):
    _check_scripts(monkeypatch, tmp_path, "exit 0")
    seen = {}

    def fake_feeding_run(cmd, timeout, sink, **kwargs):
        seen[pathlib.Path(cmd[1]).name] = timeout
        raise RuntimeError("stop")

    monkeypatch.setattr(backend, "_run_feeding", fake_feeding_run)
    for name, (script, call, timeout) in CHECKS.items():
        backend.feeding(lambda data: None, call)
        assert seen[script] == timeout, name


def test_a_check_that_runs_out_of_time_is_ended_as_subprocess_run_ends_it():
    cmd = ["bash", "-c", "echo $$; exec sleep 30"]
    got = []
    start = time.monotonic()
    with pytest.raises(subprocess.TimeoutExpired) as raised:
        backend.feeding(got.append, lambda: backend._capture(cmd, timeout=1.0))
    assert time.monotonic() - start < WAIT
    assert str(raised.value) == str(subprocess.TimeoutExpired(cmd, 1.0))
    pid = int(b"".join(got).split()[0])
    # Killed and reaped: no process of that id is left.
    with pytest.raises(ProcessLookupError):
        os.kill(pid, 0)


# --- the daemon keeps a record of the checks, the preview and the restore -------

DAEMON_CHECKS = [
    pytest.param("ProcessCheck", (), "process-check", id="process-check"),
    pytest.param("AideCheck", (), "aide-check", id="aide-check"),
    pytest.param("ComplianceScan", ("cis",), "compliance-scan", id="compliance-scan"),
    pytest.param("Preview", ("desktop",), "preview", id="preview"),
    pytest.param("RestoreBackup", ("sshd_config.bak", "/etc/ssh/sshd_config"), "restore",
                 id="restore"),
]


@pytest.mark.parametrize("method, args, action", DAEMON_CHECKS)
def test_the_caller_reads_the_output_of_a_check_while_it_runs(
        monkeypatch, tmp_path, asked, method, args, action):
    gate = tmp_path / "gate"
    _check_scripts(monkeypatch, tmp_path, (
        "printf '== piece one\\n'\n"
        f"i=0; while [ ! -e '{gate}' ] && [ \"$i\" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done\n"
        "printf '== piece two\\n'"))
    svc = linux_setupd.LinuxSetupService(bus=None)

    async def run():
        call = asyncio.ensure_future(getattr(svc, method).__wrapped__(svc, *args))
        try:
            first = await _until(svc, lambda doc: "piece one" in doc["text"])
            other = _output(svc, 0, caller=OTHER)
        finally:
            gate.touch()
        reply = json.loads(await asyncio.wait_for(call, WAIT))
        second = _output(svc, first["offset"])
        return first, other, reply, second

    first, other, reply, second = as_caller(run)
    assert first["running"] is True
    assert first["action"] == action
    assert first["text"] == "== piece one\n"
    assert other == NO_RUN
    assert second["run"] == first["run"]
    assert second["running"] is False
    assert second["text"] == "== piece two\n"
    assert second["offset"] == len(b"== piece one\n== piece two\n")
    output = "== piece one\n== piece two\n"
    if method == "Preview":
        assert reply == json.loads(REPORT_JSON)
    elif method == "RestoreBackup":
        assert reply == {"ok": True, "returncode": 0, "output": output}
    else:
        assert reply["output"] == output
