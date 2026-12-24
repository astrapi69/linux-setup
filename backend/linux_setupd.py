#!/usr/bin/env python3
import asyncio
import contextlib
import functools
import hashlib
import json
import os
import pwd
import subprocess
from concurrent.futures import ThreadPoolExecutor
from dbus_next import Message
from dbus_next.errors import DBusError
from dbus_next.service import ServiceInterface, method
from .services import (
    run_provision, get_latest, run_plan, run_process_check,
    run_aide_check, run_compliance_scan, list_backups, restore_backup,
    apply_system_setting,
)
from .storage.backups import read_backup
from .validation.names import check_profile_name
from . import auth
from .storage import settings

SERVICE = "org.astrapi.LinuxSetup1"
OBJ_PATH = "/org/astrapi/LinuxSetup1"
IFACE = "org.astrapi.LinuxSetup1"
VERSION = "0.1.0"
PLAN_CHANGED = "org.astrapi.LinuxSetup1.Error.PlanChanged"
IN_PROGRESS = "org.astrapi.LinuxSetup1.Error.InProgress"
INVALID_ARGS = "org.freedesktop.DBus.Error.InvalidArgs"

# The polkit action each method asks for before it does anything, None for
# none (the decision of 2026-12-24; backend/auth.py says what each action
# stands for). Every method of LinuxSetupService has its entry here and
# reads it through _authorize; test_daemon_method_authorization.py binds the
# table to the exported methods, so a new method needs an entry.
AUTHORIZATION = {
    "Version": None,
    "Preview": auth.READ_ACTION,
    "GetLatest": auth.READ_ACTION,
    "GetSettings": auth.READ_ACTION,
    "ListBackups": auth.READ_ACTION,
    "ReadBackup": auth.READ_ACTION,
    "Audit": auth.READ_ACTION,
    "ProcessCheck": auth.READ_ACTION,
    "AideCheck": auth.READ_ACTION,
    "ComplianceScan": auth.READ_ACTION,
    "Harden": auth.MANAGE_ACTION,
    "Fix": auth.MANAGE_ACTION,
    "RestoreBackup": auth.MANAGE_ACTION,
    "SetSettings": auth.MANAGE_ACTION,
}

UNIT = "linux-setupd.service"
# Time for the reply of the method to leave before the restart is asked for.
RESTART_DELAY_SEC = 2.0

# The guards, with the text of the IN_PROGRESS error of each. A method that
# starts a script takes its guard after the authorization and holds it until
# it has ended; a call that finds its guard taken ends at once with
# IN_PROGRESS and starts nothing. The runs that change the system or write a
# run's files (Audit, Harden, Fix, RestoreBackup, SetSettings) share RUN;
# each check, the backup listing and Preview have a guard of their own.
RUN = "run"
GUARDS = {
    RUN: "Another audit, harden, fix, restore or settings change is in progress; "
         "try again when it has finished",
    "preview": "A preview is in progress; try again when it has finished",
    "process-check": "A process check is in progress; try again when it has finished",
    "aide-check": "An AIDE check is in progress; try again when it has finished",
    "compliance-scan": "A compliance scan is in progress; try again when it has finished",
    "backup-list": "A backup listing is in progress; try again when it has finished",
}

def _is_plan(doc):
    """True for a plan document, the only thing a consent binds to.

    `provision-security.sh plan` writes {"mode": "plan", "profile": <name>,
    "actions": [...]}. run_plan returns a document with "error" when no
    plan could be computed, and its json.load returns whatever the plan
    file holds.
    """
    return (
        isinstance(doc, dict)
        and "error" not in doc
        and doc.get("mode") == "plan"
        and isinstance(doc.get("profile"), str)
        and isinstance(doc.get("actions"), list)
    )

def _plan_hash(plan):
    return hashlib.sha256(json.dumps(plan, sort_keys=True).encode("utf-8")).hexdigest()

def _profile_arg(profile):
    """The profile argument of a method, checked before anything uses it.

    A value that is not a profile name ends the call with InvalidArgs; the
    error text does not repeat the value.
    """
    try:
        return check_profile_name(profile)
    except ValueError as e:
        raise DBusError(INVALID_ARGS, str(e)) from None

def _restart_self():
    """Ask systemd to restart this service, without waiting for it.

    --no-block queues the job and returns (systemctl(1)), so the request
    is out before the stop reaches this process. Only the installed daemon
    runs as root; a test or a manual start asks systemd for nothing.
    Returns whether the request was sent.
    """
    if os.geteuid() != 0:
        return False
    try:
        subprocess.Popen(
            ["systemctl", "--no-block", "restart", UNIT],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    except OSError:
        return False
    return True

class LinuxSetupService(ServiceInterface):
    """The daemon's D-Bus interface.

    Every method except Version asks for the caller's authorization
    (auth.require_authorization) before it does anything, for the polkit
    action AUTHORIZATION names. Version tells only the version. A method
    that awaits the authorization is a coroutine function; dbus-next runs it
    as a task and turns a DBusError it raises into the error reply.

    A method that starts a script runs the backend function in a worker
    thread, so the event loop answers other calls meanwhile. It holds its
    guard (GUARDS) from after the authorization until it has ended; a call
    that finds its guard taken ends at once with IN_PROGRESS.
    """

    def __init__(self, bus=None):
        super().__init__(IFACE)
        self.bus = bus
        # Consent binding (issue #86): hash of the last previewed plan per caller.
        self._preview_hashes = {}
        # The guards taken, by name. Looked at and changed on the event
        # loop's thread only.
        self._taken = set()
        # One worker per guard: a call that took its guard always finds a
        # free worker, and the daemon runs no more threads than that.
        self._workers = ThreadPoolExecutor(max_workers=len(GUARDS),
                                           thread_name_prefix="linux-setupd")

    def _take(self, guard):
        """Take a guard, or end the call with IN_PROGRESS.

        Runs on the event loop's thread and does not await between the look
        and the take, so no other call runs in between.
        """
        if guard in self._taken:
            raise DBusError(IN_PROGRESS, GUARDS[guard])
        self._taken.add(guard)

    def _release(self, guard):
        self._taken.discard(guard)

    @contextlib.contextmanager
    def _guard(self, guard):
        """Hold a guard while the block runs, released however it ends."""
        self._take(guard)
        try:
            yield
        finally:
            self._release(guard)

    async def _authorize(self, method_name):
        """Ask polkit for the action AUTHORIZATION names for this method.

        Raises DBusError(AccessDenied) unless the caller is authorized.
        """
        await auth.require_authorization(self.bus, AUTHORIZATION[method_name])

    async def _in_thread(self, fn, *args, **kwargs):
        """Run a backend function in a worker thread and return its result."""
        loop = asyncio.get_running_loop()
        return await loop.run_in_executor(self._workers,
                                          functools.partial(fn, *args, **kwargs))

    @method()
    def Version(self) -> 's':
        return VERSION

    @method()
    async def Preview(self, profile: 's') -> 's':
        # The plan for the consent flow (issue #86). It changes nothing, but
        # the plan mode runs as root, so it asks for the read action.
        profile = _profile_arg(profile)
        await self._authorize("Preview")
        # One plan at a time: a Preview while another one runs is refused.
        with self._guard("preview"):
            plan = await self._in_thread(run_plan, profile)
        sender = auth.current_sender.get()
        if sender is not None:
            if _is_plan(plan):
                self._preview_hashes[sender] = _plan_hash(plan)
                # Bounded store (issue #113): drop oldest entries.
                while len(self._preview_hashes) > 256:
                    self._preview_hashes.pop(next(iter(self._preview_hashes)))
            else:
                # A preview without a plan ends the caller's earlier binding.
                self._preview_hashes.pop(sender, None)
        # The document goes back as it is, an error document included.
        return json.dumps(plan)

    @method()
    async def ProcessCheck(self) -> 's':
        # Process snapshot check, changes nothing (issues #58, #78).
        await self._authorize("ProcessCheck")
        with self._guard("process-check"):
            return json.dumps(await self._in_thread(run_process_check))

    @method()
    async def AideCheck(self) -> 's':
        # AIDE integrity check, changes nothing (issues #75, #78).
        await self._authorize("AideCheck")
        with self._guard("aide-check"):
            return json.dumps(await self._in_thread(run_aide_check))

    @method()
    async def ComplianceScan(self, profile: 's') -> 's':
        # OpenSCAP compliance scan, changes nothing (issues #76, #78).
        await self._authorize("ComplianceScan")
        with self._guard("compliance-scan"):
            return json.dumps(await self._in_thread(run_compliance_scan, profile))

    @method()
    async def ListBackups(self) -> 's':
        # Backup listing (issue #78).
        await self._authorize("ListBackups")
        with self._guard("backup-list"):
            return json.dumps(await self._in_thread(list_backups))

    @method()
    async def ReadBackup(self, name: 's') -> 's':
        # Backup content for inspection before restore (issue #128).
        await self._authorize("ReadBackup")
        return json.dumps(read_backup(name))

    @method()
    async def RestoreBackup(self, backup: 's', target: 's') -> 's':
        # Root-level restore: polkit-guarded; GUI asks consent first (#86 flow).
        await self._authorize("RestoreBackup")
        with self._guard(RUN):
            return json.dumps(await self._in_thread(restore_backup, backup, target))

    @method()
    async def Audit(self, profile: 's', quick: 'b') -> 's':
        profile = _profile_arg(profile)
        await self._authorize("Audit")
        with self._guard(RUN):
            extra_env = await self._caller_env()
            ok, meta = await self._in_thread(run_provision, "audit", profile=profile,
                                             quick=bool(quick), extra_env=extra_env)
        return json.dumps(meta)

    @method()
    async def Harden(self, profile: 's') -> 's':
        profile = _profile_arg(profile)
        await self._authorize("Harden")
        # The comparison with the previewed plan, the end of the binding and
        # the run are one unit under the run guard: of two calls after one
        # preview, one passes the comparison.
        self._take(RUN)
        try:
            # Consent binding (issue #86): apply only the exact previewed plan.
            sender = auth.current_sender.get()
            expected = self._preview_hashes.get(sender) if sender else None
            plan = await self._in_thread(run_plan, profile)
            if not _is_plan(plan):
                raise DBusError(
                    PLAN_CHANGED,
                    "No plan could be computed for this profile; request Preview and consent again",
                )
            current_hash = _plan_hash(plan)
            if expected is None or expected != current_hash:
                raise DBusError(
                    PLAN_CHANGED,
                    "No matching preview for this plan; request Preview and consent again",
                )
            self._preview_hashes.pop(sender, None)
            # harden installs this daemon's code and unit anew. The script must
            # not restart the service it runs in (that would end the script),
            # so it is told who started it, and the daemon restarts itself
            # once the caller has its answer.
            env = await self._caller_env()
            env["LS_DAEMON_RUN"] = "1"
            ok, meta = await self._in_thread(run_provision, "harden", profile=profile,
                                             extra_env=env)
        except BaseException:
            self._release(RUN)
            raise
        # The run guard stays taken until the restart has been asked for: the
        # restart ends every process of the service (KillMode=control-group,
        # systemd.kill(5)), a run started in between included.
        asyncio.get_running_loop().call_later(RESTART_DELAY_SEC, self._restart_after_harden)
        return json.dumps(meta)

    def _restart_after_harden(self):
        """Ask systemd for the restart after a harden run, then free the run guard."""
        try:
            _restart_self()
        finally:
            self._release(RUN)

    @method()
    async def GetLatest(self) -> 's':
        # The last finished run and its findings.
        await self._authorize("GetLatest")
        return json.dumps(get_latest())

    @method()
    async def GetSettings(self) -> 's':
        # System-level settings, changes nothing (issue #88).
        await self._authorize("GetSettings")
        return json.dumps(settings.system_store().as_dict())

    @method()
    async def SetSettings(self, key: 's', value_json: 's') -> 's':
        # System-level change: polkit-guarded; the GUI shows old -> new and
        # asks consent before calling (issue #86 flow).
        await self._authorize("SetSettings")
        with self._guard(RUN):
            store = settings.system_store()
            try:
                value = json.loads(value_json)
                stored = store.get(key)
                store.set(key, value)
            except (KeyError, ValueError) as e:
                raise DBusError("org.freedesktop.DBus.Error.InvalidArgs", str(e))
            # Apply the setting to the live system (issue #109), and store it
            # only once it is applied: a value whose apply fails, a failed
            # backup included, is not stored, so the next harden does not
            # apply it either.
            try:
                await self._in_thread(apply_system_setting, key, value)
            except Exception as e:
                raise DBusError("org.astrapi.LinuxSetup1.Error.ApplyFailed", str(e))
            try:
                store.save()
            except Exception as e:
                raise DBusError("org.astrapi.LinuxSetup1.Error.ApplyFailed",
                                await self._put_back_setting(key, stored, e))
            return json.dumps(store.as_dict())

    async def _put_back_setting(self, key, stored, save_error):
        """After a value was applied but could not be stored: apply the stored
        value again, so that system and settings.json agree, and say which of
        the two values the system now holds."""
        cause = f"{key} was applied, but settings.json could not be written ({save_error})"
        try:
            await self._in_thread(apply_system_setting, key, stored)
        except Exception as e:
            return (f"{cause}; applying the stored value again failed too ({e}), "
                    "so the system holds the new value and settings.json the old one")
        return f"{cause}; the stored value was applied again, so the system holds it as before"

    @method()
    async def Fix(self, fix_id: 's') -> 's':
        await self._authorize("Fix")
        with self._guard(RUN):
            extra_env = await self._caller_env()
            ok, meta = await self._in_thread(run_provision, "fix", profile=fix_id,
                                             extra_env=extra_env)
        return json.dumps(meta)

    async def _caller_env(self):
        """Resolve the D-Bus caller so reports land in THEIR home (issue #130).

        provision-security.sh writes the user report to the SUDO_USER home
        when HOME=/root; without this the daemon (root, no SUDO_USER)
        would write to /root and the GUI user's copy would be stale.
        """
        sender = auth.current_sender.get()
        if not sender or self.bus is None:
            return {}
        try:
            reply = await self.bus.call(Message(
                destination="org.freedesktop.DBus",
                path="/org/freedesktop/DBus",
                interface="org.freedesktop.DBus",
                member="GetConnectionUnixUserID",
                signature="s",
                body=[sender],
            ))
            pw = pwd.getpwuid(reply.body[0])
            return {"SUDO_USER": pw.pw_name, "HOME": "/root"}
        except Exception:
            return {}

async def main():
    bus = await auth.system_bus().connect()
    service = LinuxSetupService(bus=bus)
    bus.export(OBJ_PATH, service)  # ✅ ONLY 2 ARGS
    await bus.request_name(SERVICE)
    print(f"✅ {SERVICE} ready on {OBJ_PATH}")
    await asyncio.Event().wait()

if __name__ == '__main__':
    asyncio.run(main())
