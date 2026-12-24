"""When the window refreshes the last run, and what a refresh shows (issue #88). Qt-free.

gui.refresh_interval_sec (5 to 3600 seconds, 60 by default) is the time
between two refreshes. The window reads it at each tick of its timer and
again when the Settings dialog closes, so a change counts without a
restart. A refresh asks the daemon for the last run with the client's
refresh_latest, a call nobody clicked: it never puts a password prompt on
the screen, and the daemon refuses it unless polkit still keeps the
user's authorization for reading.

A refresh changes the window only when the last run has changed since the
window last showed one: then the window shows it as when it opens (the
finding cards and the status line). It changes nothing while a run the
window started goes on, while a dialog waits for the user, or when the run
that changed is the window's own, whose result the window already shows.
A refresh that is refused or fails changes nothing in the window; the
output log gets one line for it, and no other until a refresh succeeds.
"""

import json

from backend.core.settings_schema import USER_DEFAULTS, USER_SCHEMA

SETTING = "gui.refresh_interval_sec"

# The error of a call that polkit does not authorize (backend/auth.py).
ACCESS_DENIED = "org.freedesktop.DBus.Error.AccessDenied"

# The runs that store the last run: services.run_provision saves it
# (state.save_latest) for audit, harden and fix; the checks and a restore
# store none.
STORE_THE_LAST_RUN = ("audit", "harden", "fix")


def interval_sec(user_settings):
    """The setting's value, or its default when the settings cannot be read
    or hold no whole number within the schema's range."""
    rule = USER_SCHEMA[SETTING]
    default = USER_DEFAULTS[SETTING]
    if not isinstance(user_settings, dict):
        return default
    value = user_settings.get(SETTING, default)
    if isinstance(value, bool) or not isinstance(value, int):
        return default
    if not rule["min"] <= value <= rule["max"]:
        return default
    return value


def interval_ms(user_settings):
    """interval_sec in milliseconds, as a QTimer takes it."""
    return interval_sec(user_settings) * 1000


def fingerprint(reply):
    """What identifies the last run in a GetLatest reply: its state.

    The reply's own ts is the time of the answer, which changes at every
    call; it is left out.
    """
    return json.dumps(reply.get("state"), sort_keys=True, default=str)


def failure_line(reply=None, error=None):
    """The output log's line for a refresh that was refused or failed."""
    if error is not None:
        name = getattr(error, "type", None)
        text = getattr(error, "text", None) or str(error) or type(error).__name__
        if name == ACCESS_DENIED:
            return (f"Automatic refresh refused: {text}. A refresh never asks for a "
                    "password; it is served again once a click has been authorized.")
        return f"Automatic refresh failed: {name + ': ' if name else ''}{text}"
    if not isinstance(reply, dict):
        return "Automatic refresh failed: no result"
    return f"Automatic refresh failed: {reply.get('error')}"


class Refresher:
    """The refresh between two ticks. The window holds one and asks it.

    The window tells it when a run starts and ends (set_busy, run_ended)
    and when it has shown a last run (loaded); it asks it at each tick
    whether to start a refresh (tick) and, with the answer, what to do
    (answered).
    """

    def __init__(self):
        self.busy = False
        self.runs = 0
        self.pending = False
        self.shown = None
        self.adopt = False
        self.failed = False

    def set_busy(self, busy):
        """A run the window started begins (True) or has ended (False)."""
        if busy:
            self.runs += 1
        self.busy = busy

    def run_ended(self, run):
        """The window's own run has ended and the window shows its result: a
        last run it stored is taken as shown, not shown again."""
        if run in STORE_THE_LAST_RUN:
            self.adopt = True

    def loaded(self, reply):
        """The window shows the last run of this GetLatest reply."""
        self.shown = fingerprint(reply)
        self.adopt = False

    def tick(self, waiting):
        """The token of a refresh to start now, or None.

        waiting: a dialog waits for the user. No refresh while a run goes
        on, while a dialog waits, or while the one before is pending.
        """
        if self.busy or self.pending or waiting:
            return None
        self.pending = True
        return self.runs

    def answered(self, token, reply=None, error=None, waiting=False):
        """(show, line) for the answer to the refresh tick() started.

        show: the window is to show the reply's last run. line: the output
        log's line, or None. reply is what refresh_latest returned, error
        what it raised instead.
        """
        self.pending = False
        if error is not None or not isinstance(reply, dict) or reply.get("error"):
            line = None if self.failed else failure_line(reply, error)
            self.failed = True
            return False, line
        self.failed = False
        if self.busy or waiting or token != self.runs:
            # A run started since the refresh did, or a dialog waits: the
            # next tick asks again.
            return False, None
        current = fingerprint(reply)
        if self.adopt:
            self.shown = current
            self.adopt = False
            return False, None
        return current != self.shown, None
