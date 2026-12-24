# gui/backend_client.py
import asyncio
import json
from dbus_next.aio import MessageBus
from dbus_next import BusType, MessageFlag

from backend.storage.settings import user_store

SERVICE = "org.astrapi.LinuxSetup1"
OBJ_PATH = "/org/astrapi/LinuxSetup1"
IFACE = "org.astrapi.LinuxSetup1"

# The message flag of a call a person started, by a click or by opening the
# window: polkit may then ask them for a password (D-Bus Specification 0.43,
# ALLOW_INTERACTIVE_AUTHORIZATION). The daemon waits for the prompt, and so
# does the client: dbus-next's call sets no timeout of its own.
CLICK = MessageFlag.ALLOW_INTERACTIVE_AUTHORIZATION
# The flags of a call nobody started, such as a refresh on a timer: the
# daemon answers at once, refused unless polkit still keeps the caller's
# authorization, and puts no prompt on the screen.
NO_PROMPT = MessageFlag.NONE


def user_settings_store():
    """The user's own settings store (~/.config/linux-setup/settings.json),
    for the settings dialog, which writes it.

    The GUI reads and writes it without the daemon: no root is involved.
    It is the one part of backend/storage the GUI reaches, and only through
    this adapter (issue #146, tests/python/test_dependency_rules.py). To
    read the settings, BackendClient.user_settings gives them as a dict.
    """
    return user_store()


class BackendClient:
    def __init__(self):
        self.bus = None
        self.proxy_obj = None
        self.iface = None

    async def connect(self):
        self.bus = await MessageBus(bus_type=BusType.SYSTEM).connect()
        introspection = await self.bus.introspect(SERVICE, OBJ_PATH)
        self.proxy_obj = self.bus.get_proxy_object(SERVICE, OBJ_PATH, introspection)
        self.iface = self.proxy_obj.get_interface(IFACE)

    async def get_latest(self):
        reply = await self.iface.call_get_latest(flags=CLICK)
        return json.loads(reply)

    async def refresh_latest(self):
        """GetLatest for a refresh nobody clicked (gui.refresh_interval_sec):
        no password prompt; refused unless the authorization for read is kept."""
        reply = await self.iface.call_get_latest(flags=NO_PROMPT)
        return json.loads(reply)

    async def preview(self, profile="desktop"):
        reply = await self.iface.call_preview(profile, flags=CLICK)
        return json.loads(reply)

    async def process_check(self):
        reply = await self.iface.call_process_check(flags=CLICK)
        return json.loads(reply)

    async def aide_check(self):
        reply = await self.iface.call_aide_check(flags=CLICK)
        return json.loads(reply)

    async def compliance_scan(self, profile="cis"):
        reply = await self.iface.call_compliance_scan(profile, flags=CLICK)
        return json.loads(reply)

    async def list_backups(self):
        reply = await self.iface.call_list_backups(flags=CLICK)
        return json.loads(reply)

    async def read_backup(self, name: str):
        reply = await self.iface.call_read_backup(name, flags=CLICK)
        return json.loads(reply)

    async def restore_backup(self, backup: str, target: str):
        reply = await self.iface.call_restore_backup(backup, target, flags=CLICK)
        return json.loads(reply)

    async def audit(self, profile="desktop", quick=True):
        reply = await self.iface.call_audit(profile, quick, flags=CLICK)
        return json.loads(reply)

    async def harden(self, profile="desktop"):
        reply = await self.iface.call_harden(profile, flags=CLICK)
        return json.loads(reply)

    async def fix(self, fix_id: str):
        reply = await self.iface.call_fix(fix_id, flags=CLICK)
        return json.loads(reply)

    async def get_settings(self):
        reply = await self.iface.call_get_settings(flags=CLICK)
        return json.loads(reply)

    async def set_settings(self, key: str, value):
        reply = await self.iface.call_set_settings(key, json.dumps(value), flags=CLICK)
        return json.loads(reply)

    async def run_output(self, offset=0):
        """What this connection's latest run has written from the byte offset
        on (the daemon's RunOutput, issue #221). A poll nobody clicked: it
        carries no flag, and the daemon asks polkit for nothing here."""
        reply = await self.iface.call_run_output(offset, flags=NO_PROMPT)
        return json.loads(reply)

    def user_settings(self):
        """The user settings as their file holds them now (issue #88).

        Read anew at each call, so a change saved in Settings counts from
        the next action on. No D-Bus call: the user settings are the user's
        own file. None when they cannot be read; the callers then keep to
        each setting's default.
        """
        try:
            return user_store().as_dict()
        except Exception:
            return None
