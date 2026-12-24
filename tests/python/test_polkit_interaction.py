"""When polkit may put a password prompt on the screen.

The daemon asks polkit with CheckAuthorization, whose flags argument
AllowUserInteraction (1) lets polkit start an authentication agent. polkit's
Authority reference: it "SHOULD be passed ONLY if the event that triggered
the authorization check is stemming from an user action". A D-Bus caller
says that it is prepared to wait for such a prompt with the message header
flag ALLOW_INTERACTIVE_AUTHORIZATION (0x4, D-Bus Specification 0.43), which
dbus-next 0.2.3 exposes as Message.flags and takes as the keyword flags of a
proxy method (dbus_next/aio/proxy_object.py, method_fn).

The daemon's calls are made as the bus makes them: through the method
handler of auth.AuthMessageBus, with the incoming message. FakeBus stands in
for the bus the daemon asks polkit on; no test here talks to polkit.
"""

import asyncio
import inspect

import pytest
from dbus_next import BusType, Message, MessageFlag, MessageType
from dbus_next.service import ServiceInterface

from backend import auth
from backend import linux_setupd
from gui.backend_client import BackendClient

CALLER = ":1.42"
# CheckAuthorization's flags argument (polkit's CheckAuthorizationFlags).
POLKIT_NO_INTERACTION = 0
POLKIT_ALLOW_USER_INTERACTION = 1


class FakeBus:
    """The bus the daemon asks polkit on: records each call, answers with a grant."""

    def __init__(self):
        self.calls = []

    async def call(self, msg):
        self.calls.append(msg)
        return Message(
            message_type=MessageType.METHOD_RETURN,
            reply_serial=1,
            signature="(bba{ss})",
            body=[[True, False, {}]],
        )


class SendReply:
    def __init__(self):
        self.replies = []

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def __call__(self, msg):
        self.replies.append(msg)


def _polkit_flags_for(monkeypatch, message_flags):
    """Call the daemon's GetLatest with a message carrying message_flags, as
    the bus does; return the flags argument of the CheckAuthorization call."""
    monkeypatch.setattr(linux_setupd, "get_latest", lambda: {"state": None})
    polkit = FakeBus()
    svc = linux_setupd.LinuxSetupService(bus=polkit)
    get_latest = next(m for m in ServiceInterface._get_methods(svc) if m.name == "GetLatest")

    async def run():
        bus = auth.AuthMessageBus(bus_type=BusType.SYSTEM)  # not connected
        handler = bus._make_method_handler(svc, get_latest)
        send_reply = SendReply()
        handler(Message(destination=linux_setupd.SERVICE, path=linux_setupd.OBJ_PATH,
                        interface=linux_setupd.IFACE, member="GetLatest", serial=1,
                        sender=CALLER, flags=message_flags),
                send_reply)
        for _ in range(20):
            if send_reply.replies:
                break
            await asyncio.sleep(0)
        return send_reply.replies

    replies = asyncio.run(run())
    assert len(replies) == 1 and replies[0].message_type is MessageType.METHOD_RETURN
    checks = [msg for msg in polkit.calls if msg.member == "CheckAuthorization"]
    assert len(checks) == 1
    return checks[0].body[3]


def test_polkit_may_ask_the_user_when_the_call_carries_the_flag(monkeypatch):
    flags = _polkit_flags_for(monkeypatch, MessageFlag.ALLOW_INTERACTIVE_AUTHORIZATION)
    assert flags == POLKIT_ALLOW_USER_INTERACTION


def test_polkit_is_asked_for_a_call_without_the_flag(monkeypatch):
    # Today: the daemon lets polkit ask the user whatever the message says.
    assert _polkit_flags_for(monkeypatch, MessageFlag.NONE) == POLKIT_ALLOW_USER_INTERACTION


# --- the GUI's client ---------------------------------------------------------

class RecordingInterface:
    """Stand-in for the dbus-next proxy interface: records each call_* method
    called, with the flags it was given, and answers with an empty document."""

    def __init__(self):
        self.calls = []

    def __getattr__(self, name):
        if not name.startswith("call_"):
            raise AttributeError(name)

        async def call(*args, flags=MessageFlag.NONE):
            self.calls.append((name, flags))
            return "{}"

        return call


# The client's calls a click in the GUI starts, with sample arguments.
CLICK_CALLS = {
    "get_latest": (),
    "preview": ("desktop",),
    "process_check": (),
    "aide_check": (),
    "compliance_scan": ("cis",),
    "list_backups": (),
    "read_backup": ("sshd_config_20261201_000000",),
    "restore_backup": ("sshd_config_20261201_000000", "/etc/ssh/sshd_config"),
    "audit": ("desktop", True),
    "harden": ("desktop",),
    "fix": ("firewall.disabled",),
    "get_settings": (),
    "set_settings": ("mail.recipient", ""),
}


def _client_calls():
    return {name for name, fn in inspect.getmembers(BackendClient, inspect.iscoroutinefunction)
            if not name.startswith("_") and name != "connect"}


def test_every_call_of_the_client_is_in_the_list():
    assert _client_calls() == set(CLICK_CALLS)


@pytest.mark.parametrize("name", sorted(CLICK_CALLS))
def test_the_flags_of_a_call_a_click_starts(name):
    client = BackendClient()
    client.iface = RecordingInterface()
    asyncio.run(getattr(client, name)(*CLICK_CALLS[name]))
    # Today: no call carries a flag.
    assert client.iface.calls == [(f"call_{name}", MessageFlag.NONE)]
