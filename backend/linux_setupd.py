#!/usr/bin/env python3
import asyncio
import json
from dbus_next.service import ServiceInterface, method
from linux_setup_backend import run_provision, get_latest, run_plan
import auth

SERVICE = "org.astrapi.LinuxSetup1"
OBJ_PATH = "/org/astrapi/LinuxSetup1"
IFACE = "org.astrapi.LinuxSetup1"
VERSION = "0.1.0"

class LinuxSetupService(ServiceInterface):
    def __init__(self, bus=None):
        super().__init__(IFACE)
        self.bus = bus

    @method()
    def Version(self) -> 's':
        return VERSION

    @method()
    async def Preview(self, profile: 's') -> 's':
        # Read-only plan for the consent flow (issue #86): no polkit needed.
        return json.dumps(run_plan(profile))

    @method()
    async def Audit(self, profile: 's', quick: 'b') -> 's':
        await auth.require_authorization(self.bus)
        ok, meta = run_provision("audit", profile=profile, quick=bool(quick))
        return json.dumps(meta)

    @method()
    async def Harden(self, profile: 's') -> 's':
        await auth.require_authorization(self.bus)
        ok, meta = run_provision("harden", profile=profile)
        return json.dumps(meta)

    @method()
    def GetLatest(self) -> 's':
        return json.dumps(get_latest())

    @method()
    async def Fix(self, fix_id: 's') -> 's':
        await auth.require_authorization(self.bus)
        ok, meta = run_provision("fix", profile=fix_id)
        return json.dumps(meta)

async def main():
    bus = await auth.system_bus().connect()
    service = LinuxSetupService(bus=bus)
    bus.export(OBJ_PATH, service)  # ✅ ONLY 2 ARGS
    await bus.request_name(SERVICE)
    print(f"✅ {SERVICE} ready on {OBJ_PATH}")
    await asyncio.Event().wait()

if __name__ == '__main__':
    asyncio.run(main())
