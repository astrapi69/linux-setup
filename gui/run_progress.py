"""What the window shows of a run while the run goes on (issue #221). Qt-free.

The window hands every call of the daemon that starts a run to follow().
While the call is pending, follow() asks the daemon's RunOutput once per
INTERVAL_SEC for what the caller's run has written since the last answer
and hands the new text to the output log, and it tells the status line the
time since the start and the step the script is at. When the call has
ended it fetches the rest. The rule for the end: every line of the run's
log reaches the output log once and in order, also when the run was shorter
than one interval; when no live text could be read (a daemon without
RunOutput, a daemon that went away), the rest is taken from the output the
call's reply carries, as the window showed it before.

The daemon keeps one record per caller, that of its latest run, and keeps
it after the run has ended. follow() asks once before it starts the call
and leaves the run it finds then aside: that is the caller's earlier run.

The window disables the buttons that start a run while one of its calls is
pending (button_states): the daemon keeps one record per caller, so a
second run of the same window would take the output view of the first.
"""

import asyncio
import re
import time
from typing import NamedTuple, Optional

# Seconds between two questions to the daemon while a call is pending. Not
# the setting gui.refresh_interval_sec, which is about the dashboard.
INTERVAL_SEC = 1.0

# Questions per interval at most while the daemon answers with text: one
# answer holds at most 64 KiB (backend/storage/runs.py, LOG_PIECE_BYTES),
# so the output log keeps up with up to 1 MiB a second.
FETCHES_PER_TICK = 16
# Questions at most for the rest once the call has ended: 64 MiB.
FETCHES_AT_THE_END = 1024

# The lines last shown that the end compares with the reply's output, which
# holds the last 200 lines of a run's log or the last 20000 characters of a
# check's output.
LINES_KEPT = 1000

# The window's buttons that start a run on the daemon, and the others
# (gui/main_window.py; tests/python/test_gui_live_output.py binds both
# lists to the buttons the window has).
RUN_BUTTONS = (
    "btn_audit", "btn_full_audit", "btn_processes", "btn_aide", "btn_compliance",
    "btn_backups", "btn_harden", "btn_apply_all_fixes",
)
OTHER_BUTTONS = ("btn_show_details", "btn_open_report", "btn_settings")

# Terminal escape sequences: OSC (ended by BEL or ST), CSI, a character set
# designation, and the other sequences of ESC and one character (ECMA-48).
_ESCAPES = re.compile(
    r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)"
    r"|\x1b\[[0-?]*[ -/]*[@-~]"
    r"|\x1b[()*+][0-9A-Za-z]"
    r"|\x1b[@-Z\\-_]"
)
# Control characters but tab and newline.
_CONTROLS = re.compile(r"[\x00-\x08\x0b-\x1f\x7f]")

# A line log() wrote: provision-security.sh's own log() writes "== text"
# (scripts/provision-security.sh, line 31), the log() of scripts/common.sh,
# which the installers use, "[YYYY-MM-DD HH:MM:SS] text".
_STEP = re.compile(r"^(?:== |\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\] )\s*(\S.*?)\s*$")


class Progress(NamedTuple):
    """Where a pending call stands: seconds since its start, and the step."""

    elapsed: float
    step: Optional[str]


def clean(text):
    """The text as a terminal would show it, without its escape sequences.

    A carriage return inside a line leaves what came after it (a progress
    counter shows its last state); a line end of CR LF becomes LF; other
    control characters but tab are dropped.
    """
    lines = _ESCAPES.sub("", text).split("\n")
    for i, line in enumerate(lines):
        line = line.rstrip("\r")
        if "\r" in line:
            line = line.rsplit("\r", 1)[1]
        lines[i] = _CONTROLS.sub("", line)
    return "\n".join(lines)


def last_step(text, step=None):
    """The text of the last line in text that log() wrote, else step."""
    for line in reversed(text.splitlines()):
        match = _STEP.match(line)
        if match:
            return match.group(1)
    return step


def elapsed_text(seconds):
    """Seconds as M:SS, or H:MM:SS from an hour on."""
    seconds = max(0, int(seconds))
    hours, rest = divmod(seconds, 3600)
    minutes, seconds = divmod(rest, 60)
    if hours:
        return f"{hours}:{minutes:02d}:{seconds:02d}"
    return f"{minutes}:{seconds:02d}"


def status_text(label, progress):
    """The status line while a call is pending: the action, the time, the step."""
    text = f"{label} ({elapsed_text(progress.elapsed)})"
    return f"{text}: {progress.step}" if progress.step else text


def failure_text(error):
    """The line the output log gets for a call that failed or was refused.

    A D-Bus error (dbus_next.errors.DBusError) is written with its name and
    its text, so that a refusal such as org.astrapi.LinuxSetup1.Error.InProgress
    says what was refused and why.
    """
    name = getattr(error, "type", None)
    text = getattr(error, "text", None)
    if isinstance(name, str) and isinstance(text, str):
        return f"Call failed: {name}: {text}"
    detail = str(error)
    if detail:
        return f"Call failed: {type(error).__name__}: {detail}"
    return f"Call failed: {type(error).__name__}"


def button_states(busy):
    """{button attribute: enabled} for the window's buttons.

    While one of the window's calls is pending (busy), the buttons that
    start a run are disabled; the others, which start nothing on the
    daemon, stay enabled.
    """
    states = {name: not busy for name in RUN_BUTTONS}
    states.update({name: True for name in OTHER_BUTTONS})
    return states


def remaining_output(shown, output):
    """What of a reply's output comes after the lines already shown.

    output ends like the run's log; shown is the list of the lines shown
    last. The longest start of output that the shown lines end with was
    shown already; the rest is returned. Without such an overlap the whole
    output is returned.
    """
    lines = output.splitlines(keepends=True)
    bare = [line.rstrip("\r\n") for line in lines]
    shown = list(shown)
    for overlap in range(min(len(bare), len(shown)), 0, -1):
        if shown[-overlap:] == bare[:overlap]:
            return "".join(lines[overlap:])
    return output


class _Follower:
    """The state of follow(): which run is this call's, and what was shown."""

    def __init__(self, client, on_text):
        self.client = client
        self.on_text = on_text
        self.live = True        # the daemon answers RunOutput
        self.earlier = None     # the id of the caller's run before this call
        self.run = None         # the id of this call's run, once seen
        self.offset = 0
        self.complete = False   # the run has ended and all of it was shown
        self.step = None
        self.lines = []

    async def ask(self, offset):
        """RunOutput's document, or None once the daemon does not answer."""
        if not self.live:
            return None
        try:
            doc = await self.client.run_output(offset)
        except Exception:
            # A daemon without RunOutput, or one that went away.
            self.live = False
            return None
        if not isinstance(doc, dict):
            self.live = False
            return None
        return doc

    async def begin(self):
        doc = await self.ask(0)
        if doc is not None:
            self.earlier = doc.get("run")

    async def fetch(self, most):
        """Ask until the daemon has no more text, at most `most` times."""
        for _ in range(most):
            doc = await self.ask(self.offset)
            if doc is None:
                return
            run = doc.get("run")
            if run is None or run == self.earlier:
                return  # no run of this call (yet, or any more)
            if run != self.run:
                seen_before = self.run is not None
                self.run, self.offset, self.complete = run, 0, False
                if seen_before:
                    continue  # another run: read it from its start
            text = doc.get("text")
            after = doc.get("offset")
            if not isinstance(text, str) or not isinstance(after, int) or after < self.offset:
                self.live = False
                return
            self.offset = after
            if text:
                self.show(text)
            elif not doc.get("running"):
                self.complete = True
                return
            else:
                return

    def show(self, text):
        text = clean(text)
        if not text:
            return
        self.step = last_step(text, self.step)
        self.lines.extend(text.splitlines())
        del self.lines[:-LINES_KEPT]
        self.on_text(text)

    def finish(self, reply):
        """Show what of the reply's output the live text has not shown."""
        if self.complete:
            return
        output = reply.get("output") if isinstance(reply, dict) else None
        if not isinstance(output, str) or not output:
            return
        rest = remaining_output(self.lines, clean(output))
        if rest:
            self.show(rest)


async def follow(client, call, on_text, on_progress, interval=INTERVAL_SEC,
                 clock=time.monotonic):
    """Await call, a pending call of the daemon, while showing its run.

    client is the window's BackendClient (its run_output); call a coroutine
    of one of its methods, not started yet. on_text gets the run's new text,
    cleaned (clean), once and in order; on_progress gets a Progress once per
    interval while the call is pending. Returns what the call returns and
    raises what it raises; when it fails, the text shown up to then stays.
    """
    started = clock()
    follower = _Follower(client, on_text)
    # Before the call starts: the caller's earlier run, which is not this one.
    try:
        await follower.begin()
    except BaseException:
        call.close()  # never started; closed, so that it is not left unawaited
        raise
    task = asyncio.ensure_future(call)
    try:
        while not task.done():
            on_progress(Progress(clock() - started, follower.step))
            await asyncio.wait({task}, timeout=interval)
            if not task.done():
                await follower.fetch(FETCHES_PER_TICK)
    except BaseException:
        task.cancel()
        raise
    # The rest, however the call ended.
    await follower.fetch(FETCHES_AT_THE_END)
    reply = task.result()
    follower.finish(reply)
    return reply
