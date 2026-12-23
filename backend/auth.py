#!/usr/bin/env python3
"""Polkit authorization for the linux-setup D-Bus daemon (issue #62).

State-changing methods (Audit, Harden, Fix) must be authorized via
org.astrapi.linux-setup.manage before execution. Fails closed: no sender
context, polkit refusal, or polkit unavailable all raise AccessDenied.

Only one answer is a grant: a method return of polkit's result signature
(bba{ss}) whose is_authorized field is True. dbus_next's MessageBus.call
hands an error reply back as a message, like a method return; it counts
as polkit being unavailable.

dbus_next does not pass the caller's bus name to method handlers, so
AuthMessageBus wraps the method handler and publishes msg.sender through
a ContextVar (copied into async method tasks by asyncio.ensure_future).
"""

from contextvars import ContextVar

from dbus_next import BusType, Message, MessageType, Variant
from dbus_next.aio import MessageBus
from dbus_next.errors import DBusError

POLKIT_BUS = "org.freedesktop.PolicyKit1"
POLKIT_PATH = "/org/freedesktop/PolicyKit1/Authority"
POLKIT_IFACE = "org.freedesktop.PolicyKit1.Authority"
# Out argument "result" of CheckAuthorization: is_authorized, is_challenge, details.
POLKIT_RESULT_SIGNATURE = "(bba{ss})"
ACTION_ID = "org.astrapi.linux-setup.manage"
ACCESS_DENIED = "org.freedesktop.DBus.Error.AccessDenied"

current_sender = ContextVar("current_sender", default=None)


class AuthMessageBus(MessageBus):
    """MessageBus that exposes the caller's unique bus name to methods."""

    def _make_method_handler(self, interface, method):
        inner = super()._make_method_handler(interface, method)

        def handler(msg, send_reply):
            token = current_sender.set(msg.sender)
            try:
                return inner(msg, send_reply)
            finally:
                current_sender.reset(token)

        return handler


def _is_grant(reply):
    """True only for polkit's own answer that the caller is authorized."""
    if not isinstance(reply, Message):
        return False
    if reply.message_type is not MessageType.METHOD_RETURN:
        return False
    if reply.signature != POLKIT_RESULT_SIGNATURE:
        return False
    body = reply.body
    if not isinstance(body, (list, tuple)) or len(body) != 1:
        return False
    result = body[0]
    if not isinstance(result, (list, tuple)) or len(result) != 3:
        return False
    is_authorized, is_challenge, details = result
    if not isinstance(is_challenge, bool) or not isinstance(details, dict):
        return False
    return is_authorized is True


async def require_authorization(bus, action_id=ACTION_ID):
    """Raise DBusError(AccessDenied) unless polkit authorizes the caller.

    Returns True only for a method return of signature (bba{ss}) whose
    first field is True. Every other outcome raises AccessDenied: an error
    reply, a reply of another type, signature or shape, no reply at all,
    and any exception from the call. CancelledError, KeyboardInterrupt and
    SystemExit pass through unchanged.
    """
    sender = current_sender.get()
    if sender is None:
        raise DBusError(ACCESS_DENIED, "no sender context; cannot authorize")

    subject = ("system-bus-name", {"name": Variant("s", sender)})
    try:
        reply = await bus.call(
            Message(
                destination=POLKIT_BUS,
                path=POLKIT_PATH,
                interface=POLKIT_IFACE,
                member="CheckAuthorization",
                signature="(sa{sv})sa{ss}us",
                # flags=1: allow-user-interaction; cancellation_id=""
                body=[subject, action_id, {}, 1, ""],
            )
        )
    except DBusError as e:
        # Fail closed when polkit is unreachable.
        raise DBusError(ACCESS_DENIED, f"polkit unavailable: {e.type}") from e
    except Exception as e:
        # Fail closed on any other failure of the call, a closed connection
        # among them. CancelledError, KeyboardInterrupt and SystemExit derive
        # from BaseException, not Exception, and pass through.
        raise DBusError(ACCESS_DENIED, f"polkit unavailable: {type(e).__name__}") from e

    if isinstance(reply, Message) and reply.message_type is MessageType.ERROR:
        # The bus returns an error reply as a message; it is no answer.
        raise DBusError(ACCESS_DENIED, f"polkit unavailable: {reply.error_name}")
    if not _is_grant(reply):
        raise DBusError(ACCESS_DENIED, f"not authorized for {action_id}")
    return True


def system_bus():
    return AuthMessageBus(bus_type=BusType.SYSTEM)
