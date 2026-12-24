# gui/backend_client.py
import asyncio
import json
from dbus_next.aio import MessageBus
from dbus_next import BusType

from backend.storage.settings import user_store

SERVICE = "org.astrapi.LinuxSetup1"
OBJ_PATH = "/org/astrapi/LinuxSetup1"
IFACE = "org.astrapi.LinuxSetup1"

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
        reply = await self.iface.call_get_latest()
        return json.loads(reply)

    async def preview(self, profile="desktop"):
        reply = await self.iface.call_preview(profile)
        return json.loads(reply)

    async def process_check(self):
        reply = await self.iface.call_process_check()
        return json.loads(reply)

    async def aide_check(self):
        reply = await self.iface.call_aide_check()
        return json.loads(reply)

    async def compliance_scan(self, profile="cis"):
        reply = await self.iface.call_compliance_scan(profile)
        return json.loads(reply)

    async def list_backups(self):
        reply = await self.iface.call_list_backups()
        return json.loads(reply)

    async def read_backup(self, name: str):
        reply = await self.iface.call_read_backup(name)
        return json.loads(reply)

    async def restore_backup(self, backup: str, target: str):
        reply = await self.iface.call_restore_backup(backup, target)
        return json.loads(reply)

    async def audit(self, profile="desktop", quick=True):
        reply = await self.iface.call_audit(profile, quick)
        return json.loads(reply)

    async def harden(self, profile="desktop"):
        reply = await self.iface.call_harden(profile)
        return json.loads(reply)

    async def fix(self, fix_id: str):
        reply = await self.iface.call_fix(fix_id)
        return json.loads(reply)

    async def get_settings(self):
        reply = await self.iface.call_get_settings()
        return json.loads(reply)

    async def set_settings(self, key: str, value):
        reply = await self.iface.call_set_settings(key, json.dumps(value))
        return json.loads(reply)

    async def run_output(self, offset=0):
        """What this connection's latest run has written from the byte offset
        on (the daemon's RunOutput, issue #221)."""
        reply = await self.iface.call_run_output(offset)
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
