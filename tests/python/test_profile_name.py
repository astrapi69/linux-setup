"""A profile is a name, never a path.

Every way a profile enters, the daemon's Preview, Audit and Harden, the
backend's run_plan and run_provision and the CLI's --profile, takes it only
as the name of a file in security/profiles: 1 to 64 ASCII letters, digits,
"_" and "-", the first a letter or digit. Any other value is refused before
a process starts or a preview binding is stored. In fix mode run_provision's
profile carries the fix id, and the compliance scan's profile is an
OpenSCAP profile id: neither is a profile of security/profiles.
"""

import asyncio
import subprocess
import sys
from pathlib import Path

import pytest
from dbus_next.errors import DBusError

from backend import auth
from backend import services as backend
from backend import linux_setup_cli as cli
from backend import linux_setupd
from backend.storage import reports as report_store, runs as run_files, state as state_store
from backend.validation import names

REPO_ROOT = Path(__file__).resolve().parents[2]

CALLER = ":1.42"

NOT_A_NAME = [
    pytest.param("../profiles/server", id="separator"),
    pytest.param("./desktop", id="dot-segment"),
    pytest.param("..", id="parent-directory"),
    pytest.param("/desktop", id="absolute-path"),
    pytest.param("", id="empty"),
    pytest.param("-desktop", id="leading-hyphen"),
    pytest.param("desktop\nserver", id="newline-inside"),
    pytest.param("desktop\n", id="trailing-newline"),
    pytest.param("a" * 65, id="65-characters"),
    pytest.param("desktop.conf", id="name-with-conf"),
    pytest.param("d\u0435sktop", id="non-ascii-letter"),
]
# run_provision takes "" as "no profile given": the script's default.
NOT_A_NAME_GIVEN = [p for p in NOT_A_NAME if p.values[0] != ""]

PROFILE_NAMES = sorted(p.stem for p in (REPO_ROOT / "security" / "profiles").glob("*.conf"))

PLAN = {"mode": "plan", "profile": "desktop", "actions": []}
META = {"ok": True, "mode": "audit", "profile": "desktop", "returncode": 0,
        "findings": [], "artifacts": {}}


class Processes:
    """Stand-in for subprocess.run: records each command, starts nothing."""

    def __init__(self):
        self.commands = []

    def __call__(self, cmd, **kwargs):
        self.commands.append(list(cmd))
        return subprocess.CompletedProcess(cmd, 1, stdout="", stderr="")


@pytest.fixture
def processes(tmp_path, monkeypatch):
    monkeypatch.setattr(run_files, "LOG_BASE", str(tmp_path / "log"))
    monkeypatch.setattr(report_store, "REPORT_DIR", str(tmp_path / "reports"))
    monkeypatch.setattr(state_store, "STATE_DIR", str(tmp_path / "state"))
    monkeypatch.delenv("SUDO_USER", raising=False)
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    stand_in = Processes()
    monkeypatch.setattr(backend.subprocess, "run", stand_in)
    # A daemon method that hands a script's output over while it runs
    # (issue #221) starts the script through _run_feeding instead.
    monkeypatch.setattr(backend, "_run_feeding",
                        lambda cmd, timeout, sink, **kwargs: stand_in(cmd, timeout=timeout, **kwargs))
    return stand_in


def outcome_of(call):
    """"refused" when call raises ValueError, else "ran"."""
    try:
        call()
    except ValueError:
        return "refused"
    return "ran"


def test_the_tree_has_profiles():
    assert {"desktop", "server", "minimal"} <= set(PROFILE_NAMES)


# --- the rule -----------------------------------------------------------------

@pytest.mark.parametrize("value", NOT_A_NAME + [
    pytest.param(None, id="none"),
    pytest.param(b"desktop", id="bytes"),
])
def test_check_profile_name_refuses_what_is_not_a_name(value):
    with pytest.raises(ValueError) as exc:
        names.check_profile_name(value)
    if isinstance(value, str) and value:
        assert value not in str(exc.value)


@pytest.mark.parametrize("name", PROFILE_NAMES + [
    pytest.param("a", id="one-character"),
    pytest.param("a" * 64, id="64-characters"),
    pytest.param("Z9_-x", id="every-kind-of-character"),
])
def test_check_profile_name_takes_a_name(name):
    assert names.check_profile_name(name) == name


# --- backend ------------------------------------------------------------------

@pytest.mark.parametrize("value", NOT_A_NAME)
def test_run_plan_takes_only_a_profile_name(processes, value):
    outcome = outcome_of(lambda: backend.run_plan(value))
    assert outcome == "refused"
    assert processes.commands == []


@pytest.mark.parametrize("mode", ["audit", "harden"])
@pytest.mark.parametrize("value", NOT_A_NAME_GIVEN)
def test_run_provision_takes_only_a_profile_name(processes, mode, value):
    outcome = outcome_of(lambda: backend.run_provision(mode, profile=value))
    assert outcome == "refused"
    assert processes.commands == []


@pytest.mark.parametrize("name", PROFILE_NAMES)
def test_run_plan_passes_each_profile_of_the_tree_on(processes, name):
    backend.run_plan(name)
    assert processes.commands[0][-3:] == ["plan", "--profile", name]


@pytest.mark.parametrize("name", PROFILE_NAMES)
def test_run_provision_passes_each_profile_of_the_tree_on(processes, name):
    backend.run_provision("audit", profile=name)
    assert processes.commands[0][-3:] == ["audit", "--profile", name]


def test_run_provision_leaves_an_empty_profile_to_the_scripts_default(processes):
    backend.run_provision("audit")
    assert processes.commands[0][-1] == "audit"
    assert "--profile" not in processes.commands[0]


def test_run_provision_passes_a_fix_id_on_as_it_is(processes):
    backend.run_provision("fix", profile="ssh.password_auth_enabled")
    assert processes.commands[0][-3:] == ["fix", "--fix", "ssh.password_auth_enabled"]


# --- daemon -------------------------------------------------------------------

@pytest.fixture
def daemon(processes, monkeypatch):
    async def allow(bus, action_id=auth.ACTION_ID):
        return True

    monkeypatch.setattr(auth, "require_authorization", allow)
    return linux_setupd.LinuxSetupService(bus=None)


async def daemon_outcome(call):
    """The D-Bus error type and text a method call ends with, or "ran"."""
    token = auth.current_sender.set(CALLER)
    try:
        try:
            await call()
        except DBusError as e:
            return e.type, e.text
        return "ran", None
    finally:
        auth.current_sender.reset(token)


DAEMON_CALLS = [
    pytest.param(lambda svc, v: svc.Preview.__wrapped__(svc, v), id="Preview"),
    pytest.param(lambda svc, v: svc.Audit.__wrapped__(svc, v, True), id="Audit"),
    pytest.param(lambda svc, v: svc.Harden.__wrapped__(svc, v), id="Harden"),
]


@pytest.mark.parametrize("call", DAEMON_CALLS)
@pytest.mark.parametrize("value", NOT_A_NAME)
def test_daemon_method_takes_only_a_profile_name(daemon, processes, call, value):
    kind, text = asyncio.run(daemon_outcome(lambda: call(daemon, value)))
    assert kind == "org.freedesktop.DBus.Error.InvalidArgs"
    if value:
        assert value not in text
    assert processes.commands == []
    assert daemon._preview_hashes == {}


@pytest.mark.parametrize("name", PROFILE_NAMES)
def test_preview_takes_each_profile_of_the_tree(daemon, processes, name):
    kind, _text = asyncio.run(daemon_outcome(lambda: daemon.Preview.__wrapped__(daemon, name)))
    assert kind == "ran"
    assert processes.commands[0][-2:] == ["--profile", name]
    # The stand-in's run ends with return code 1, so run_plan returns an
    # error document and no plan: only a plan is bound (test_plan_binding.py).
    assert CALLER not in daemon._preview_hashes


# --- CLI ----------------------------------------------------------------------

def run_cli(monkeypatch, argv):
    monkeypatch.setattr(sys, "argv", ["linux-setup-cli"] + argv)
    calls = []
    monkeypatch.setattr(cli, "run_plan",
                        lambda profile="desktop": calls.append(("plan", profile)) or PLAN)
    monkeypatch.setattr(cli, "run_provision",
                        lambda mode, profile="", quick=False: calls.append((mode, profile)) or (True, META))

    class FakeStdin:
        def isatty(self):
            return False

    monkeypatch.setattr(sys, "stdin", FakeStdin())
    code = 0
    try:
        cli.main()
    except SystemExit as exc:
        code = exc.code or 0
    return code, calls


CLI_COMMANDS = [
    pytest.param(["plan"], id="plan"),
    pytest.param(["audit"], id="audit"),
    pytest.param(["harden", "--yes"], id="harden"),
]


@pytest.mark.parametrize("argv", CLI_COMMANDS)
@pytest.mark.parametrize("value", NOT_A_NAME)
def test_cli_takes_only_a_profile_name(monkeypatch, argv, value):
    code, calls = run_cli(monkeypatch, argv + [f"--profile={value}"])
    assert code == 2
    assert calls == []


@pytest.mark.parametrize("argv", CLI_COMMANDS)
def test_cli_passes_a_profile_name_on(monkeypatch, argv):
    code, calls = run_cli(monkeypatch, argv + ["--profile=server"])
    assert code == 0
    assert calls == [(argv[0], "server")]
