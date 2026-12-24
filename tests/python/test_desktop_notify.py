"""The desktop notification: gui/desktop_notify.py (issue #88).

The stand-in for the session bus marshals every message with dbus-next's
own code, as the library does before it sends one (Message._marshall,
which checks the body against the signature), so a body that does not fit
Notify's signature fails here as it would on a desktop. No test talks to a
real bus.
"""

import asyncio
import inspect

import pytest
from dbus_next import Message, MessageType
from dbus_next.errors import DBusError, SignatureBodyMismatchError

from gui import desktop_notify


class StandInBus:
    """Takes a call as the session bus would: marshalled, then answered."""

    def __init__(self, reply=None, raises=None):
        self.reply = reply
        self.raises = raises
        self.sent = []
        self.disconnected = False

    async def call(self, msg):
        msg._marshall()
        self.sent.append(msg)
        if self.raises is not None:
            raise self.raises
        if self.reply is not None:
            return self.reply
        return Message(message_type=MessageType.METHOD_RETURN, reply_serial=1,
                       signature="u", body=[7])

    def disconnect(self):
        self.disconnected = True


def _connect(bus):
    async def connect():
        return bus
    return connect


def test_the_call_is_notify_of_the_desktop_notifications_specification():
    msg = desktop_notify.notify_message("Quick audit finished: no findings")
    assert (msg.destination, msg.path, msg.interface, msg.member) == (
        "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
        "org.freedesktop.Notifications", "Notify")
    # UINT32 Notify(STRING app_name, UINT32 replaces_id, STRING app_icon,
    # STRING summary, STRING body, as actions, a{sv} hints, INT32 expire_timeout)
    assert msg.signature == "susssasa{sv}i"
    assert msg.body == ["linux-setup", 0, "", "Quick audit finished: no findings", "",
                        [], {}, -1]
    msg._marshall()


def test_the_stand_in_refuses_a_body_that_does_not_fit_the_signature():
    wrong = Message(destination=desktop_notify.SERVICE, path=desktop_notify.PATH,
                    interface=desktop_notify.INTERFACE, member="Notify",
                    signature=desktop_notify.SIGNATURE,
                    body=["linux-setup", "0", "", "s", "", (), {}, -1])
    bus = StandInBus()
    with pytest.raises(SignatureBodyMismatchError):
        asyncio.run(bus.call(wrong))


def test_a_notification_the_server_took():
    bus = StandInBus()
    assert asyncio.run(desktop_notify.notify("Fix x was not applied: boom",
                                             connect=_connect(bus))) is None
    assert [m.body[3] for m in bus.sent] == ["Fix x was not applied: boom"]
    assert bus.disconnected


def test_a_session_without_a_notification_server_is_told_not_raised():
    error = Message(message_type=MessageType.ERROR, reply_serial=1,
                    error_name="org.freedesktop.DBus.Error.ServiceUnknown",
                    signature="s",
                    body=["The name org.freedesktop.Notifications was not provided"])
    bus = StandInBus(reply=error)
    text = asyncio.run(desktop_notify.notify("x", connect=_connect(bus)))
    assert text == ("Desktop notification not shown: org.freedesktop.DBus.Error.ServiceUnknown: "
                    "The name org.freedesktop.Notifications was not provided")
    assert bus.disconnected


def test_a_call_that_raises_is_told_not_raised():
    bus = StandInBus(raises=DBusError("org.freedesktop.DBus.Error.NoReply", "no answer"))
    text = asyncio.run(desktop_notify.notify("x", connect=_connect(bus)))
    assert text == "Desktop notification not shown: org.freedesktop.DBus.Error.NoReply: no answer"
    assert bus.disconnected


def test_a_session_without_a_bus_is_told_not_raised():
    async def no_bus():
        raise FileNotFoundError("no session bus address")

    text = asyncio.run(desktop_notify.notify("x", connect=no_bus))
    assert text == "Desktop notification not shown: no session bus address"


def test_the_notification_goes_to_the_session_bus_not_the_system_bus():
    source = inspect.getsource(desktop_notify._session_bus)
    assert "BusType.SESSION" in source
    assert "SYSTEM" not in inspect.getsource(desktop_notify)
