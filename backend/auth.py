#!/usr/bin/env python3
"""Polkit authorization for the linux-setup D-Bus daemon (issue #62).

Two actions, declared in packaging/polkit/org.astrapi.linux-setup.policy
(the decision of 2026-12-24). Every method of the daemon but Version and
RunOutput asks for one of them before it does anything; which one is the
table linux_setupd.AUTHORIZATION. RunOutput (issue #221) answers only the
caller of a run with that run's output, which the caller's authorization
for the run covers:

- READ_ACTION, org.astrapi.linux-setup.read: the methods that read the
  state or run an audit or a check, Preview among them (it computes the plan
  as root): Preview, GetLatest, GetSettings, ListBackups, ReadBackup, Audit,
  ProcessCheck, AideCheck, ComplianceScan.
- MANAGE_ACTION, org.astrapi.linux-setup.manage: the methods that change
  the system: Harden, Fix, RestoreBackup, SetSettings. The policy gives
  manage the annotation org.freedesktop.policykit.imply with read, so a
  caller authorized for manage is authorized for read as well (polkit(8),
  "Known annotations").

Fails closed: no sender context, polkit refusal, or polkit unavailable all
raise AccessDenied.

polkit may ask the user for a password (CheckAuthorization's flag
AllowUserInteraction) only when the method call's message carries the
header flag ALLOW_INTERACTIVE_AUTHORIZATION: the caller says with it that a
person started the call and waits for a prompt (D-Bus Specification 0.43;
polkit's Authority reference: AllowUserInteraction "SHOULD be passed ONLY if
the event that triggered the authorization check is stemming from an user
action"). Without the flag the check is made without interaction: a caller
whose authorization polkit still keeps is served, any other is refused at
once with AccessDenied, as on a refused prompt.

Only one answer is a grant: a method return of polkit's result signature
(bba{ss}) whose is_authorized field is True. dbus_next's MessageBus.call
hands an error reply back as a message, like a method return; it counts
as polkit being unavailable.

dbus_next does not pass the caller's bus name or the message's flags to
method handlers, so AuthMessageBus wraps the method handler and publishes
msg.sender and msg.flags through ContextVars (copied into async method
tasks by asyncio.ensure_future).
"""

from contextvars import ContextVar

from dbus_next import BusType, Message, MessageFlag, MessageType, Variant
from dbus_next.aio import MessageBus
from dbus_next.errors import DBusError

POLKIT_BUS = "org.freedesktop.PolicyKit1"
POLKIT_PATH = "/org/freedesktop/PolicyKit1/Authority"
POLKIT_IFACE = "org.freedesktop.PolicyKit1.Authority"
# Out argument "result" of CheckAuthorization: is_authorized, is_challenge, details.
POLKIT_RESULT_SIGNATURE = "(bba{ss})"
READ_ACTION = "org.astrapi.linux-setup.read"
MANAGE_ACTION = "org.astrapi.linux-setup.manage"
# What require_authorization asks for when its caller names no action: the
# stronger of the two.
ACTION_ID = MANAGE_ACTION
ACCESS_DENIED = "org.freedesktop.DBus.Error.AccessDenied"
# CheckAuthorization's flags argument (polkit's CheckAuthorizationFlags).
POLKIT_NO_INTERACTION = 0
POLKIT_ALLOW_USER_INTERACTION = 1

current_sender = ContextVar("current_sender", default=None)
# The header flags of the method call being handled; a call that did not
# come through AuthMessageBus counts as one without flags.
current_message_flags = ContextVar("current_message_flags", default=MessageFlag.NONE)


class AuthMessageBus(MessageBus):
    """MessageBus that exposes the caller's unique bus name and the call's
    message flags to methods."""

    def _make_method_handler(self, interface, method):
        inner = super()._make_method_handler(interface, method)

        def handler(msg, send_reply):
            sender = current_sender.set(msg.sender)
            flags = current_message_flags.set(msg.flags)
            try:
                return inner(msg, send_reply)
            finally:
                current_message_flags.reset(flags)
                current_sender.reset(sender)

        return handler


def _polkit_flags():
    """AllowUserInteraction for a call whose message allows it, else none."""
    if current_message_flags.get() & MessageFlag.ALLOW_INTERACTIVE_AUTHORIZATION:
        return POLKIT_ALLOW_USER_INTERACTION
    return POLKIT_NO_INTERACTION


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

    # The subject is the STRUCT (sa{sv}). dbus_next checks a body against its
    # signature when it sends the message and takes a STRUCT only as a list
    # (dbus_next 0.2.3, signature.py, _verify_struct); a tuple is refused
    # before anything reaches polkit.
    subject = ["system-bus-name", {"name": Variant("s", sender)}]
    try:
        reply = await bus.call(
            Message(
                destination=POLKIT_BUS,
                path=POLKIT_PATH,
                interface=POLKIT_IFACE,
                member="CheckAuthorization",
                signature="(sa{sv})sa{ss}us",
                # flags: allow-user-interaction only when the call allows
                # it (_polkit_flags); cancellation_id=""
                body=[subject, action_id, {}, _polkit_flags(), ""],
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
