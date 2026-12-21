"""Tests for issue #62: polkit enforcement in the D-Bus daemon.

TDD: written before the implementation. The daemon must check
org.astrapi.linux-setup.manage via polkit for state-changing methods
(Audit, Harden, Fix), fail closed when polkit is unavailable, and the
D-Bus conf must allow unprivileged method calls (polkit then gates them).
"""

import asyncio
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "backend"))

from dbus_next import BusType, Message, MessageType, Variant  # noqa: E402
from dbus_next.errors import DBusError  # noqa: E402
from dbus_next.service import ServiceInterface, method  # noqa: E402

import auth  # noqa: E402
import linux_setupd  # noqa: E402


class FakeBus:
    """Minimal bus stub: call() returns a canned reply or raises."""

    def __init__(self, reply=None, error=None):
        self.reply = reply
        self.error = error
        self.calls = []

    async def call(self, msg):
        self.calls.append(msg)
        if self.error:
            raise self.error
        return self.reply


def polkit_reply(authorized):
    return Message(
        message_type=MessageType.METHOD_RETURN,
        reply_serial=1,
        body=[[authorized, False, {}]],
    )


def test_dbus_conf_allows_unprivileged_method_calls():
    conf = REPO_ROOT / "packaging" / "dbus" / "org.astrapi.LinuxSetup1.conf"
    root = ET.parse(conf).getroot()
    default = root.find("./policy[@context='default']")
    assert default is not None, "need a default policy so users can call the service"
    allows = [
        el.get("send_destination")
        for el in default.findall("allow")
    ]
    assert "org.astrapi.LinuxSetup1" in allows


def test_require_authorization_denies_without_sender_context():
    async def run():
        with pytest.raises(DBusError) as exc:
            await auth.require_authorization(FakeBus())
        assert "AccessDenied" in exc.value.type

    asyncio.run(run())


def test_require_authorization_passes_when_polkit_authorizes():
    async def run():
        token = auth.current_sender.set(":1.42")
        try:
            bus = FakeBus(reply=polkit_reply(True))
            assert await auth.require_authorization(bus) is True
            msg = bus.calls[0]
            assert msg.member == "CheckAuthorization"
            assert msg.destination == "org.freedesktop.PolicyKit1"
            subject = msg.body[0]
            assert subject[0] == "system-bus-name"
            assert subject[1]["name"].value == ":1.42"
            assert msg.body[1] == auth.ACTION_ID
        finally:
            auth.current_sender.reset(token)

    asyncio.run(run())


def test_require_authorization_denies_when_polkit_refuses():
    async def run():
        token = auth.current_sender.set(":1.42")
        try:
            with pytest.raises(DBusError) as exc:
                await auth.require_authorization(FakeBus(reply=polkit_reply(False)))
            assert "AccessDenied" in exc.value.type
        finally:
            auth.current_sender.reset(token)

    asyncio.run(run())


def test_require_authorization_fails_closed_when_polkit_missing():
    async def run():
        token = auth.current_sender.set(":1.42")
        try:
            err = DBusError("org.freedesktop.DBus.Error.ServiceUnknown", "no polkit")
            with pytest.raises(DBusError) as exc:
                await auth.require_authorization(FakeBus(error=err))
            assert "AccessDenied" in exc.value.type
        finally:
            auth.current_sender.reset(token)

    asyncio.run(run())


def test_auth_bus_captures_sender_for_sync_methods():
    class Echo(ServiceInterface):
        def __init__(self):
            super().__init__("test.Echo")

        @method()
        def Who(self) -> "s":
            return auth.current_sender.get() or ""

    async def run():
        bus = auth.AuthMessageBus(bus_type=BusType.SYSTEM)  # not connected
        iface = Echo()
        m = vars(Echo)["Who"].__dict__["__DBUS_METHOD"]
        handler = bus._make_method_handler(iface, m)

        replies = []

        class SendReply:
            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False

            def __call__(self, msg):
                replies.append(msg)

        msg = Message(
            destination="test.Echo",
            path="/test",
            interface="test.Echo",
            member="Who",
            serial=1,
            sender=":1.99",
        )
        handler(msg, SendReply())
        assert replies and replies[0].body == [":1.99"]
        assert auth.current_sender.get() is None  # cleaned up

    asyncio.run(run())


def test_auth_bus_captures_sender_for_async_methods():
    class Echo(ServiceInterface):
        def __init__(self):
            super().__init__("test.Echo")

        @method()
        async def Who(self) -> "s":
            return auth.current_sender.get() or ""

    async def run():
        bus = auth.AuthMessageBus(bus_type=BusType.SYSTEM)
        iface = Echo()
        m = vars(Echo)["Who"].__dict__["__DBUS_METHOD"]
        handler = bus._make_method_handler(iface, m)
        replies = []

        class SendReply:
            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False

            def __call__(self, msg):
                replies.append(msg)

        msg = Message(
            destination="test.Echo",
            path="/test",
            interface="test.Echo",
            member="Who",
            serial=1,
            sender=":1.77",
        )
        handler(msg, SendReply())
        for _ in range(5):
            await asyncio.sleep(0)
        assert replies and replies[0].body == [":1.77"]

    asyncio.run(run())


def test_daemon_state_changing_methods_require_authorization(monkeypatch):
    async def deny(bus, action_id=auth.ACTION_ID):
        raise DBusError("org.freedesktop.DBus.Error.AccessDenied", "denied")

    monkeypatch.setattr(auth, "require_authorization", deny)
    svc = linux_setupd.LinuxSetupService(bus=FakeBus())

    async def run():
        for coro in (
            svc.Audit.__wrapped__(svc, "desktop", True),
            svc.Harden.__wrapped__(svc, "desktop"),
            svc.Fix.__wrapped__(svc, "firewall.disabled"),
        ):
            with pytest.raises(DBusError) as exc:
                await coro
            assert "AccessDenied" in exc.value.type

    asyncio.run(run())


def test_daemon_readonly_methods_do_not_require_authorization(monkeypatch):
    async def deny(bus, action_id=auth.ACTION_ID):
        raise DBusError("org.freedesktop.DBus.Error.AccessDenied", "denied")

    monkeypatch.setattr(auth, "require_authorization", deny)
    svc = linux_setupd.LinuxSetupService(bus=FakeBus())
    assert svc.Version.__wrapped__(svc) == linux_setupd.VERSION
