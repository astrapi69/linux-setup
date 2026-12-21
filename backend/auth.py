#!/usr/bin/env python3
"""Polkit authorization for the linux-setup D-Bus daemon (issue #62).

State-changing methods (Audit, Harden, Fix) must be authorized via
org.astrapi.linux-setup.manage before execution. Fails closed: no sender
context, polkit refusal, or polkit unavailable all raise AccessDenied.

dbus_next does not pass the caller's bus name to method handlers, so
AuthMessageBus wraps the method handler and publishes msg.sender through
a ContextVar (copied into async method tasks by asyncio.ensure_future).
"""

from contextvars import ContextVar

from dbus_next import BusType, Message, Variant
from dbus_next.aio import MessageBus
from dbus_next.errors import DBusError

POLKIT_BUS = "org.freedesktop.PolicyKit1"
POLKIT_PATH = "/org/freedesktop/PolicyKit1/Authority"
POLKIT_IFACE = "org.freedesktop.PolicyKit1.Authority"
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


async def require_authorization(bus, action_id=ACTION_ID):
    """Raise DBusError(AccessDenied) unless polkit authorizes the caller."""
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

    result = reply.body[0]
    if not result[0]:
        raise DBusError(ACCESS_DENIED, f"not authorized for {action_id}")
    return True


def system_bus():
    return AuthMessageBus(bus_type=BusType.SYSTEM)
