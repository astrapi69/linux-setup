"""What the window shows of a run while the run goes on (issue #221).

gui/run_progress.py holds every decision that needs no Qt: how the window
follows a call of the daemon (follow: it asks the daemon's RunOutput at an
interval while the call is pending and hands new text on), what of the
text it shows (terminal escape sequences removed), the step the script is
at, the time since the start as text, the rule for the end (every line of
the run's log once and in order; without live text, the reply's output as
before) and which buttons are disabled while a call is pending.

The daemon is stood in for by FakeDaemon below, which keeps one record as
the daemon keeps one per caller and reads its log with the daemon's own
reader (backend/storage/runs.py, read_log_from). The tests run the module
with an interval of a hundredth of a second; every wait has a timeout.
"""

import asyncio
import time

import pytest
from dbus_next.errors import DBusError

from backend import linux_setupd
from backend.storage import runs as run_files
from gui import run_progress

# Seconds; the upper bound of every wait in this file.
WAIT = 10.0
# The interval of the tests.
FAST = 0.01

NO_RUN = {"run": None, "action": None, "started": None, "running": False,
          "offset": 0, "text": ""}


class FakeDaemon:
    """Stands in for the client of the daemon (gui/backend_client.py).

    run_output answers as the daemon's RunOutput does for the caller: the
    record of its latest run, or NO_RUN. The test starts a run, writes its
    log and ends it. fail, when set, is raised by every later run_output.
    """

    def __init__(self, tmp_path):
        self.dir = tmp_path
        self.run = None
        self.action = None
        self.running = False
        self.log = None
        self.asked = []
        self.fail = None

    def start(self, run="r1", action="audit"):
        self.run, self.action, self.running = run, action, True
        self.log = self.dir / f"{run}.log"
        self.log.write_bytes(b"")

    def write(self, data):
        with open(self.log, "ab") as log:
            log.write(data)

    def end(self):
        self.running = False

    async def run_output(self, offset=0):
        self.asked.append(offset)
        if self.fail is not None:
            raise self.fail
        if self.run is None:
            return dict(NO_RUN)
        text, after = run_files.read_log_from(str(self.log), offset, ended=not self.running)
        return {"run": self.run, "action": self.action,
                "started": "2026-12-24T10:00:00+00:00", "running": self.running,
                "offset": after, "text": text}


async def until(condition):
    """Wait until condition() holds (at most WAIT)."""
    loop = asyncio.get_running_loop()
    deadline = loop.time() + WAIT
    while not condition():
        assert loop.time() < deadline, "the condition never held"
        await asyncio.sleep(FAST / 2)


def follow(daemon, call, texts=None, progress=None, **kwargs):
    """Run run_progress.follow on call() with the interval FAST.

    Returns what it returned, or the exception it raised, and the lists of
    what reached on_text and on_progress.
    """
    texts = [] if texts is None else texts
    progress = [] if progress is None else progress
    kwargs.setdefault("interval", FAST)

    async def run():
        try:
            return await run_progress.follow(daemon, call(), texts.append, progress.append, **kwargs)
        except Exception as e:
            return e

    return asyncio.run(run()), texts, progress


# --- following a call ------------------------------------------------------------

def test_text_arrives_in_pieces_once_and_in_order_while_the_run_goes_on(tmp_path):
    daemon = FakeDaemon(tmp_path)
    texts = []
    running_when_shown = []
    whole = "== step one\nfirst line\n== step two\nsecond line\nlast line\n"

    async def call():
        daemon.start()
        daemon.write(b"== step one\nfirst line\n")
        await until(lambda: "first line" in "".join(texts))
        running_when_shown.append(daemon.running)
        daemon.write(b"== step two\nsecond line\n")
        await until(lambda: "second line" in "".join(texts))
        daemon.write(b"last line\n")
        daemon.end()
        return {"ok": True, "output": whole}

    reply, texts, _ = follow(daemon, call, texts=texts)
    assert reply == {"ok": True, "output": whole}
    assert running_when_shown == [True]
    assert len(texts) >= 3
    assert "".join(texts) == whole


def test_a_run_shorter_than_the_interval_is_shown_whole_at_its_end(tmp_path):
    daemon = FakeDaemon(tmp_path)

    async def call():
        daemon.start()
        daemon.write(b"== only step\ndone")
        daemon.end()
        return {"output": "== only step\ndone"}

    began = time.monotonic()
    reply, texts, _ = follow(daemon, call, interval=WAIT)
    assert time.monotonic() - began < WAIT / 2
    assert "".join(texts) == "== only step\ndone"


def test_a_lot_of_text_at_once_arrives_whole_and_in_order(tmp_path):
    daemon = FakeDaemon(tmp_path)
    data = b"".join(b"line %05d %s\n" % (i, b"z" * 60) for i in range(5000))
    assert len(data) > 4 * run_files.LOG_PIECE_BYTES
    texts = []

    async def call():
        daemon.start()
        daemon.write(data)
        await until(lambda: len("".join(texts)) == len(data))
        daemon.end()
        return {"output": ""}

    reply, texts, _ = follow(daemon, call, texts=texts)
    assert "".join(texts).encode("utf-8") == data


def test_the_record_of_the_callers_earlier_run_is_not_shown(tmp_path):
    daemon = FakeDaemon(tmp_path)
    daemon.start("earlier")
    daemon.write(b"earlier output\n")
    daemon.end()

    async def call():
        # Polls during this time find the earlier run's record.
        await asyncio.sleep(5 * FAST)
        daemon.start("this")
        daemon.write(b"this output\n")
        daemon.end()
        return {"output": "this output\n"}

    reply, texts, _ = follow(daemon, call)
    assert "".join(texts) == "this output\n"


def test_a_call_without_a_run_of_its_own_shows_the_output_of_its_reply(tmp_path):
    # An action whose daemon method keeps no record shows its output at the end.
    daemon = FakeDaemon(tmp_path)
    daemon.start("earlier")
    daemon.write(b"earlier output\n")
    daemon.end()

    async def call():
        await asyncio.sleep(3 * FAST)
        return {"findings": [], "output": "Checked 3 processes\n"}

    reply, texts, _ = follow(daemon, call)
    assert texts == ["Checked 3 processes\n"]


@pytest.mark.parametrize("error", [
    AttributeError("'ProxyInterface' object has no attribute 'call_run_output'"),
    DBusError("org.freedesktop.DBus.Error.UnknownMethod", "No such method 'RunOutput'"),
], ids=["not-in-the-introspection", "unknown-method"])
def test_a_daemon_without_run_output_shows_the_reply_output_as_before(tmp_path, error):
    daemon = FakeDaemon(tmp_path)
    daemon.fail = error

    async def call():
        await asyncio.sleep(3 * FAST)
        return {"output": "\x1b[1;34m== Installing packages\x1b[0m\nline\n"}

    reply, texts, _ = follow(daemon, call)
    assert texts == ["== Installing packages\nline\n"]
    # It asked once and not again.
    assert daemon.asked == [0]


def test_a_daemon_that_goes_away_in_the_middle_leaves_no_line_out_and_none_twice(tmp_path):
    daemon = FakeDaemon(tmp_path)
    texts = []

    async def call():
        daemon.start()
        daemon.write(b"one\ntwo\n")
        await until(lambda: "two" in "".join(texts))
        daemon.fail = ConnectionError("the bus is gone")
        daemon.write(b"three\nfour\n")
        await asyncio.sleep(3 * FAST)
        # The reply holds the end of the log, as run_provision's output does.
        return {"output": "two\nthree\nfour\n"}

    reply, texts, _ = follow(daemon, call, texts=texts)
    assert "".join(texts) == "one\ntwo\nthree\nfour\n"


def test_a_call_that_fails_raises_after_the_output_it_has_shown(tmp_path):
    daemon = FakeDaemon(tmp_path)
    texts = []

    async def call():
        daemon.start()
        daemon.write(b"one\n")
        await until(lambda: "one" in "".join(texts))
        daemon.fail = ConnectionError("the bus is gone")
        raise ConnectionError("the daemon went away")

    outcome, texts, _ = follow(daemon, call, texts=texts)
    assert isinstance(outcome, ConnectionError) and str(outcome) == "the daemon went away"
    assert texts == ["one\n"]


def test_a_refused_call_raises_its_error_and_shows_nothing(tmp_path):
    daemon = FakeDaemon(tmp_path)
    refusal = DBusError(linux_setupd.IN_PROGRESS, linux_setupd.GUARDS[linux_setupd.RUN])

    async def call():
        raise refusal

    outcome, texts, _ = follow(daemon, call)
    assert outcome is refusal
    assert texts == []


def test_the_progress_tells_the_time_since_the_start_and_the_step(tmp_path):
    daemon = FakeDaemon(tmp_path)
    now = [100.0]
    progress = []

    async def call():
        await until(lambda: progress)
        daemon.start()
        daemon.write(b"\x1b[1;34m== Installing packages\x1b[0m\napt output\n")
        await until(lambda: any(p.step == "Installing packages" for p in progress))
        now[0] = 165.0
        await until(lambda: any(p.elapsed == 65.0 for p in progress))
        daemon.end()
        return {"output": ""}

    reply, _, progress = follow(daemon, call, progress=progress, clock=lambda: now[0])
    assert progress[0] == run_progress.Progress(0.0, None)
    assert run_progress.Progress(65.0, "Installing packages") in progress


# --- the parts -------------------------------------------------------------------

@pytest.mark.parametrize("raw, shown", [
    ("\x1b[1;34m== step\x1b[0m\n", "== step\n"),
    ("\x1b[2K\x1b[1Gcleared\n", "cleared\n"),
    ("\x1b]0;a title\x07text\n", "text\n"),
    ("progress 10%\rprogress 100%\n", "progress 100%\n"),
    ("a line from Windows\r\n", "a line from Windows\n"),
    ("bell\x07 and backspace\x08\n", "bell and backspace\n"),
    ("a tab\tstays\n", "a tab\tstays\n"),
    ("ä ✔ ⚠ stay\n", "ä ✔ ⚠ stay\n"),
    ("no end", "no end"),
], ids=["colour", "erase-and-move", "window-title", "carriage-return", "crlf",
        "control-characters", "tab", "unicode", "unfinished-line"])
def test_terminal_escape_sequences_are_removed(raw, shown):
    assert run_progress.clean(raw) == shown


@pytest.mark.parametrize("text, step", [
    # provision-security.sh's own log() (its line 31).
    ("\x1b[1;34m== Installing packages\x1b[0m\nsome output\n", "Installing packages"),
    # log() of scripts/common.sh, which the installers it calls use.
    ("[2026-12-24 10:00:00] Initialising the AIDE database\n", "Initialising the AIDE database"),
    ("== first\n== second\nplain output\n", "second"),
    ("no step here\n", None),
    ("!! a warning\n", None),
], ids=["provision-log", "common-log", "the-last-one", "none", "a-warning-is-no-step"])
def test_the_step_is_the_last_line_log_wrote(text, step):
    assert run_progress.last_step(run_progress.clean(text)) == step


def test_a_text_without_a_step_keeps_the_step_before():
    assert run_progress.last_step("plain output\n", "Installing packages") == "Installing packages"
    assert run_progress.last_step("== Next\n", "Installing packages") == "Next"


@pytest.mark.parametrize("seconds, text", [
    (0, "0:00"), (5.9, "0:05"), (65, "1:05"), (600, "10:00"), (3725, "1:02:05"), (-3, "0:00"),
])
def test_the_elapsed_time_as_text(seconds, text):
    assert run_progress.elapsed_text(seconds) == text


def test_the_status_line():
    assert run_progress.status_text(
        "Running quick audit", run_progress.Progress(65, "Installing packages")
    ) == "Running quick audit (1:05): Installing packages"
    assert run_progress.status_text(
        "Running quick audit", run_progress.Progress(5, None)) == "Running quick audit (0:05)"


def test_a_failed_call_is_written_with_its_error_name_and_text():
    text = linux_setupd.GUARDS[linux_setupd.RUN]
    refusal = DBusError(linux_setupd.IN_PROGRESS, text)
    assert run_progress.failure_text(refusal) == f"Call failed: {linux_setupd.IN_PROGRESS}: {text}"
    assert run_progress.failure_text(ConnectionError("the bus is gone")) == (
        "Call failed: ConnectionError: the bus is gone")
    assert run_progress.failure_text(TimeoutError()) == "Call failed: TimeoutError"


@pytest.mark.parametrize("shown, output, rest", [
    ([], "a\nb\n", "a\nb\n"),
    (["a", "b"], "a\nb\nc\n", "c\n"),
    (["x", "a", "b"], "a\nb\nc", "c"),
    (["a", "b", "c"], "b\nc\n", ""),
    (["q"], "a\nb\n", "a\nb\n"),
    (["a", "a"], "a\na\na\n", "a\n"),
], ids=["nothing-shown", "the-rest", "the-tail-overlaps", "all-shown", "no-overlap", "repeated-lines"])
def test_the_rest_of_the_output_after_what_was_shown(shown, output, rest):
    assert run_progress.remaining_output(shown, output) == rest


def test_the_interval_is_one_second():
    assert run_progress.INTERVAL_SEC == 1.0


# --- the buttons -----------------------------------------------------------------

def test_while_a_call_is_pending_the_buttons_that_start_a_run_are_disabled():
    assert run_progress.RUN_BUTTONS == (
        "btn_audit", "btn_full_audit", "btn_processes", "btn_aide", "btn_compliance",
        "btn_backups", "btn_harden", "btn_apply_all_fixes")
    assert run_progress.OTHER_BUTTONS == ("btn_show_details", "btn_open_report", "btn_settings")
    busy = run_progress.button_states(True)
    idle = run_progress.button_states(False)
    every = set(run_progress.RUN_BUTTONS) | set(run_progress.OTHER_BUTTONS)
    assert set(busy) == set(idle) == every
    assert {name for name, enabled in busy.items() if not enabled} == set(run_progress.RUN_BUTTONS)
    assert all(idle.values())
