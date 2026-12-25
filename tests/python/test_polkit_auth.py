"""Tests for issue #62: polkit enforcement in the D-Bus daemon.

TDD: written before the implementation. The daemon must check the caller
via polkit, for org.astrapi.linux-setup.read or org.astrapi.linux-setup.manage
as linux_setupd.AUTHORIZATION says per method (the table is bound in
test_daemon_method_authorization.py), fail closed when polkit is
unavailable, and the D-Bus conf must allow unprivileged method calls
(polkit then gates them).
"""

import asyncio
import io
import os
import pwd
import xml.etree.ElementTree as ET
from pathlib import Path

import pytest
from dbus_next import BusType, Message, MessageType, Variant
from dbus_next._private.unmarshaller import Unmarshaller
from dbus_next.errors import DBusError
from dbus_next.service import ServiceInterface, method

from backend import auth
from backend import linux_setupd

REPO_ROOT = Path(__file__).resolve().parents[2]


class FakeBus:
    """Minimal bus stub: call() returns a canned reply or raises.

    Each message is first marshalled with the library's own code, as
    MessageBus.send does, so a body the library would refuse to send fails
    here too (see "the messages as the library sends and delivers them"
    below).
    """

    def __init__(self, reply=None, error=None):
        self.reply = reply
        self.error = error
        self.calls = []

    async def call(self, msg):
        self.calls.append(msg)
        msg._marshall()
        if self.error:
            raise self.error
        return self.reply


def polkit_reply(authorized):
    # As polkit sends it: CheckAuthorization's result has signature (bba{ss}).
    return Message(
        message_type=MessageType.METHOD_RETURN,
        reply_serial=1,
        signature="(bba{ss})",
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


def test_require_authorization_asks_polkit_for_the_action_it_is_given():
    async def run():
        token = auth.current_sender.set(":1.42")
        try:
            bus = FakeBus(reply=polkit_reply(True))
            assert await auth.require_authorization(bus, "org.astrapi.linux-setup.read") is True
            return [msg.body[1] for msg in bus.calls]
        finally:
            auth.current_sender.reset(token)

    assert asyncio.run(run()) == ["org.astrapi.linux-setup.read"]


def test_the_action_asked_for_by_default_is_manage():
    # A call that names no action is held to the stronger one.
    assert auth.ACTION_ID == auth.MANAGE_ACTION == "org.astrapi.linux-setup.manage"
    assert auth.READ_ACTION == "org.astrapi.linux-setup.read"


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


def test_version_answers_without_asking_for_an_authorization(monkeypatch):
    asked = []

    async def deny(bus, action_id=auth.ACTION_ID):
        asked.append(action_id)
        raise DBusError("org.freedesktop.DBus.Error.AccessDenied", "denied")

    monkeypatch.setattr(auth, "require_authorization", deny)
    bus = FakeBus()
    svc = linux_setupd.LinuxSetupService(bus=bus)
    assert svc.Version.__wrapped__(svc) == linux_setupd.VERSION
    assert asked == []
    assert bus.calls == []


# What counts as a grant. dbus_next's MessageBus.call hands back the reply
# message for a method return and for an error reply alike (the branch
# "An ERROR or a METHOD_RETURN" in message_bus.py); only its proxy objects
# raise an error reply as DBusError. The stand-in replies below are built
# the way the library builds them (Message.new_error, new_method_return).
# polkit answers CheckAuthorization with one struct of signature (bba{ss}):
# is_authorized, is_challenge, details.

POLKIT_RESULT_SIGNATURE = "(bba{ss})"
CALLER = ":1.42"


def error_reply(name="org.freedesktop.DBus.Error.ServiceUnknown",
                text="The name org.freedesktop.PolicyKit1 was not provided by any .service files"):
    return Message(
        message_type=MessageType.ERROR,
        error_name=name,
        reply_serial=1,
        signature="s",
        body=[text],
    )


def method_return(signature, body):
    return Message(
        message_type=MessageType.METHOD_RETURN,
        reply_serial=1,
        signature=signature,
        body=body,
    )


async def authorization_outcome(bus):
    """Ask require_authorization on behalf of CALLER and name the outcome.

    "granted" for a True result, "denied" for DBusError(AccessDenied),
    otherwise the name of whatever else came out of it.
    """
    token = auth.current_sender.set(CALLER)
    try:
        try:
            granted = await auth.require_authorization(bus)
        except DBusError as e:
            return "denied" if e.type == auth.ACCESS_DENIED else e.type
        except Exception as e:
            return type(e).__name__
        return "granted" if granted is True else repr(granted)
    finally:
        auth.current_sender.reset(token)


def test_an_error_reply_returned_by_the_bus_is_not_a_grant():
    bus = FakeBus(reply=error_reply())
    outcome = asyncio.run(authorization_outcome(bus))
    assert len(bus.calls) == 1, "the outcome must come from the polkit call"
    assert outcome == "denied"


GRANT = [True, False, {}]

NOT_A_GRANT = [
    pytest.param(dict(reply=None), id="no-reply-message"),
    pytest.param(
        dict(reply=error_reply("org.freedesktop.DBus.Error.AccessDenied", "Rejected send message")),
        id="error-reply-from-the-bus-policy",
    ),
    pytest.param(dict(reply=error_reply(text="")), id="error-reply-with-empty-text"),
    pytest.param(dict(reply=method_return("", [GRANT])), id="method-return-without-signature"),
    pytest.param(dict(reply=method_return("(bb)", [[True, False]])), id="method-return-of-another-signature"),
    pytest.param(dict(reply=method_return(POLKIT_RESULT_SIGNATURE, [])), id="method-return-with-empty-body"),
    pytest.param(dict(reply=method_return(POLKIT_RESULT_SIGNATURE, ["true"])),
                 id="result-is-a-string-not-a-struct"),
    pytest.param(dict(reply=method_return(POLKIT_RESULT_SIGNATURE, [[1, False, {}]])),
                 id="first-field-is-an-int-not-a-bool"),
    pytest.param(dict(reply=method_return(POLKIT_RESULT_SIGNATURE, [["false", False, {}]])),
                 id="first-field-is-a-string-not-a-bool"),
    pytest.param(dict(reply=method_return(POLKIT_RESULT_SIGNATURE, [[True]])), id="struct-with-one-field"),
    pytest.param(dict(reply=method_return(POLKIT_RESULT_SIGNATURE, [GRANT, "more"])),
                 id="body-with-a-second-value"),
    pytest.param(
        dict(reply=Message(
            message_type=MessageType.SIGNAL,
            path=auth.POLKIT_PATH,
            interface=auth.POLKIT_IFACE,
            member="Changed",
            signature=POLKIT_RESULT_SIGNATURE,
            body=[GRANT],
        )),
        id="signal-instead-of-a-method-return",
    ),
    pytest.param(dict(reply=method_return(POLKIT_RESULT_SIGNATURE, [[False, False, {}]])),
                 id="polkit-says-not-authorized"),
    pytest.param(dict(reply=method_return(POLKIT_RESULT_SIGNATURE, [[False, True, {}]])),
                 id="polkit-says-a-challenge-is-needed"),
    pytest.param(dict(error=EOFError()), id="connection-closed-while-waiting"),
    pytest.param(dict(error=ConnectionResetError("connection reset")), id="connection-reset"),
]


@pytest.mark.parametrize("fake_bus", NOT_A_GRANT)
def test_only_a_polkit_result_with_is_authorized_true_is_a_grant(fake_bus):
    bus = FakeBus(**fake_bus)
    outcome = asyncio.run(authorization_outcome(bus))
    assert len(bus.calls) == 1, "the outcome must come from the polkit call"
    assert outcome == "denied"


@pytest.mark.parametrize(
    "result",
    [
        pytest.param([True, False, {}], id="authorized"),
        pytest.param([True, False, {"polkit.retains_authorization_after_challenge": "1"}],
                     id="authorized-with-details"),
    ],
)
def test_a_polkit_result_with_is_authorized_true_is_a_grant(result):
    bus = FakeBus(reply=method_return(POLKIT_RESULT_SIGNATURE, [result]))
    assert asyncio.run(authorization_outcome(bus)) == "granted"


@pytest.mark.parametrize(
    "exc_type",
    [
        pytest.param(asyncio.CancelledError, id="cancelled"),
        pytest.param(KeyboardInterrupt, id="keyboard-interrupt"),
        pytest.param(SystemExit, id="system-exit"),
    ],
)
def test_cancellation_and_interpreter_exit_pass_through_the_check(exc_type):
    async def run():
        token = auth.current_sender.set(CALLER)
        try:
            with pytest.raises(exc_type):
                await auth.require_authorization(FakeBus(error=exc_type()))
        finally:
            auth.current_sender.reset(token)

    asyncio.run(run())


STATE_CHANGING_CALLS = [
    pytest.param(lambda svc: svc.Audit.__wrapped__(svc, "desktop", True), id="Audit"),
    pytest.param(lambda svc: svc.Fix.__wrapped__(svc, "firewall.disabled"), id="Fix"),
    pytest.param(lambda svc: svc.RestoreBackup.__wrapped__(svc, "sshd_config.20261201", "/etc/ssh/sshd_config"),
                 id="RestoreBackup"),
]


@pytest.mark.parametrize("call", STATE_CHANGING_CALLS)
def test_a_daemon_method_does_not_run_when_polkit_answers_with_an_error(call, monkeypatch):
    started = []
    monkeypatch.setattr(linux_setupd, "run_provision",
                        lambda *a, **k: started.append(("run_provision",) + a) or (True, {"ok": True}))
    monkeypatch.setattr(linux_setupd, "restore_backup",
                        lambda *a, **k: started.append(("restore_backup",) + a) or {"ok": True})
    svc = linux_setupd.LinuxSetupService(bus=FakeBus(reply=error_reply()))

    async def run():
        token = auth.current_sender.set(CALLER)
        try:
            try:
                await call(svc)
            except DBusError as e:
                return e.type
            return "ran"
        finally:
            auth.current_sender.reset(token)

    outcome = asyncio.run(run())
    assert outcome == auth.ACCESS_DENIED
    assert started == []


# --- the messages as the library sends and delivers them ----------------------
# dbus_next 0.2.3 checks a message's body against its signature only when it
# sends it: MessageBus.call hands the message to MessageBus.send, whose writer
# runs Message._marshall (aio/message_bus.py, buffer_message, lines 76-78);
# _marshall builds a Marshaller (message.py, line 215), and the Marshaller's
# constructor runs SignatureTree.verify (_private/marshaller.py, line 8). There
# a STRUCT must be a Python list; a tuple is refused with
# SignatureBodyMismatchError (signature.py, _verify_struct, lines 231-235).
# A reply reaches the caller as the library's Unmarshaller reads it
# (aio/message_bus.py, line 401): a STRUCT as a list (read_struct), a BOOLEAN
# as True or False (read_boolean), an ARRAY of DICT_ENTRY as a dict.
# FakeBus above marshals every message it is given the same way.


def delivered(message):
    """The message as the library delivers it to the receiver: marshalled
    with the library's own code, then read back by its Unmarshaller."""
    if message is None:
        return None
    return Unmarshaller(io.BytesIO(bytes(message._marshall()))).unmarshall()


class LibraryBus(FakeBus):
    """A stand-in bus that sends each message through the library's own
    marshalling, as MessageBus.send does, and hands back its reply as the
    library's Unmarshaller would deliver it."""

    async def call(self, msg):
        return delivered(await super().call(msg))


def test_polkit_is_asked_with_a_body_the_library_sends():
    # The subject of CheckAuthorization, the STRUCT (sa{sv}), is a list, so
    # the library sends the message and polkit's answer decides.
    bus = LibraryBus(reply=polkit_reply(True))

    async def run():
        token = auth.current_sender.set(CALLER)
        try:
            return await auth.require_authorization(bus, auth.READ_ACTION)
        finally:
            auth.current_sender.reset(token)

    assert asyncio.run(run()) is True
    assert len(bus.calls) == 1
    subject, action, details, flags, cancellation_id = bus.calls[0].body
    assert subject == ["system-bus-name", {"name": Variant("s", CALLER)}]
    assert (action, details, cancellation_id) == (auth.READ_ACTION, {}, "")


def test_a_refusal_delivered_by_the_library_is_access_denied():
    bus = LibraryBus(reply=polkit_reply(False))
    assert asyncio.run(authorization_outcome(bus)) == "denied"
    assert len(bus.calls) == 1


@pytest.mark.parametrize(
    "reply",
    [
        pytest.param(polkit_reply(True), id="authorized"),
        pytest.param(polkit_reply(False), id="not-authorized"),
        pytest.param(method_return(POLKIT_RESULT_SIGNATURE, [[False, True, {}]]), id="challenge"),
        pytest.param(method_return(POLKIT_RESULT_SIGNATURE,
                                   [[True, False, {"polkit.retains_authorization_after_challenge": "1"}]]),
                     id="authorized-with-details"),
        pytest.param(error_reply(), id="error-reply"),
    ],
)
def test_the_stand_in_replies_have_the_shape_the_library_delivers(reply):
    received = delivered(reply)
    assert received.message_type is reply.message_type
    assert received.signature == reply.signature
    assert received.body == reply.body
    assert auth._is_grant(received) is auth._is_grant(reply)


def test_only_the_delivered_answer_authorized_is_a_grant():
    assert auth._is_grant(delivered(polkit_reply(True))) is True
    for reply in (polkit_reply(False),
                  method_return(POLKIT_RESULT_SIGNATURE, [[False, True, {}]]),
                  error_reply()):
        assert auth._is_grant(delivered(reply)) is False


def test_the_daemon_asks_the_bus_for_the_callers_user_with_a_body_the_library_sends():
    # Audit, Harden and Fix learn the caller's user from the bus (issue #130).
    uid = os.getuid()
    bus = LibraryBus(reply=method_return("u", [uid]))
    svc = linux_setupd.LinuxSetupService(bus=bus)

    async def run():
        token = auth.current_sender.set(CALLER)
        try:
            return await svc._caller_env()
        finally:
            auth.current_sender.reset(token)

    assert asyncio.run(run()) == {"SUDO_USER": pwd.getpwuid(uid).pw_name, "HOME": "/root"}
    assert [msg.member for msg in bus.calls] == ["GetConnectionUnixUserID"]
    assert bus.calls[0].body == [CALLER]
