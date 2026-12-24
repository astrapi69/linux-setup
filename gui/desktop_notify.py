"""A desktop notification on the user's session bus (issue #88).

The GUI calls Notify of org.freedesktop.Notifications, the interface of the
Desktop Notifications Specification, with dbus-next, the D-Bus library the
GUI already uses for the daemon. The call goes to the session bus as the
user the GUI runs as; nothing of it touches the daemon or polkit.

Qt's own QSystemTrayIcon.showMessage sends the same Notify call on such a
desktop (qtbase 6.10.0, src/gui/platform/unix/dbustray/qdbustrayicon.cpp),
but only while a system tray is there (a registered
org.kde.StatusNotifierWatcher) and the window shows a tray icon. Called
directly, the notification needs only a notification server.
"""

from dbus_next import BusType, Message, MessageType
from dbus_next.aio import MessageBus

SERVICE = "org.freedesktop.Notifications"
PATH = "/org/freedesktop/Notifications"
INTERFACE = "org.freedesktop.Notifications"
SIGNATURE = "susssasa{sv}i"

APP_NAME = "linux-setup"
# The server's own default time on screen (expire_timeout -1).
SERVER_DEFAULT_TIMEOUT = -1


def notify_message(summary, body=""):
    """The Notify call: replaces nothing (0), no icon, no actions, no hints."""
    return Message(
        destination=SERVICE, path=PATH, interface=INTERFACE, member="Notify",
        signature=SIGNATURE,
        body=[APP_NAME, 0, "", summary, body, [], {}, SERVER_DEFAULT_TIMEOUT],
    )


async def _session_bus():
    return await MessageBus(bus_type=BusType.SESSION).connect()


async def notify(summary, body="", connect=_session_bus):
    """Show a notification; None when the server took it, else why not.

    Never raises: a session without a bus or without a notification server
    is told in the returned text, which the window writes into its output
    log. dbus-next hands an error reply back as a message, not as an
    exception, so the reply's type is checked.
    """
    bus = None
    try:
        bus = await connect()
        reply = await bus.call(notify_message(summary, body))
        if reply is None or reply.message_type is not MessageType.METHOD_RETURN:
            name = getattr(reply, "error_name", None) or "no reply"
            text = reply.body[0] if reply is not None and reply.body else ""
            detail = f": {text}" if isinstance(text, str) and text else ""
            return f"Desktop notification not shown: {name}{detail}"
        return None
    except Exception as e:
        name = getattr(e, "type", None)
        detail = getattr(e, "text", None) or str(e) or type(e).__name__
        return f"Desktop notification not shown: {name + ': ' if name else ''}{detail}"
    finally:
        if bus is not None:
            bus.disconnect()
