"""The GUI runs the full audit as well as the quick one (issue #78).

Issue #78 makes every security capability reachable from the GUI as from
the CLI. Since issue #151 the scanners run only in audit, and a quick audit
(--quick) leaves chkrootkit out (scripts/provision-security.sh). The CLI
runs it with `audit` without --quick; the GUI with Run Full Audit, next to
Run Quick Audit. The two actions are gui/audit_actions.py (Qt-free).

main_window.py needs PySide6, which CI does not install, so what each
audit button sends is read from its source with ast. The way from the
client to the script runs as Python here.
"""

import ast
import asyncio
import importlib
import inspect
from pathlib import Path
from types import SimpleNamespace

import pytest
from dbus_next import MessageFlag

from backend import auth
from backend import services as backend
from backend import linux_setupd
from backend.storage import reports as report_store, runs as run_files, state as state_store
from gui.backend_client import BackendClient

REPO_ROOT = Path(__file__).resolve().parents[2]
MAIN_WINDOW = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")

# What BackendClient.audit sends when its caller leaves quick out.
CLIENT_QUICK_DEFAULT = inspect.signature(BackendClient.audit).parameters["quick"].default


def _gui_modules(tree):
    """The modules the source imports from its own package (from . import x)."""
    modules = {}
    for node in tree.body:
        if isinstance(node, ast.ImportFrom) and node.level == 1 and node.module is None:
            for alias in node.names:
                modules[alias.asname or alias.name] = importlib.import_module(f"gui.{alias.name}")
    return modules


def _value(node, names):
    """The value of a constant, a name or an attribute chain."""
    if isinstance(node, ast.Constant):
        return node.value
    if isinstance(node, ast.Name):
        return names[node.id]
    if isinstance(node, ast.Attribute):
        return getattr(_value(node.value, names), node.attr)
    raise AssertionError(f"not a constant, name or attribute: {ast.unparse(node)}")


def _self_attr(node):
    """'x' for the expression self.x, else None."""
    if isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name) and node.value.id == "self":
        return node.attr
    return None


def _calls(root, function):
    """The calls under root whose function is written as `function`."""
    return [n for n in ast.walk(root) if isinstance(n, ast.Call) and ast.unparse(n.func) == function]


def _audit_buttons(src, modules=None):
    """What each button that starts run_audit sends: {attribute: (label, quick, progress)}.

    A button counts when __init__ creates it as self.<attribute> =
    ...QPushButton(<label>) and connects its clicked signal to a call of
    self.run_audit(...). That call's arguments are bound to run_audit's
    parameters; with them the quick argument of run_audit's client.audit
    call and the text of its _begin_action call are resolved. `modules`
    stands in for the modules the source imports from the gui package.
    """
    tree = ast.parse(src)
    names = _gui_modules(tree) if modules is None else dict(modules)
    methods = {n.name: n for n in ast.walk(tree)
               if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef))}
    init, run_audit = methods["__init__"], methods["run_audit"]

    audit_calls = _calls(run_audit, "self.client.audit")
    assert len(audit_calls) == 1, "run_audit must call client.audit once"
    assert len(_calls(tree, "self.client.audit")) == 1, "only run_audit may call client.audit"
    begin_calls = _calls(run_audit, "self._begin_action")
    assert len(begin_calls) == 1, "run_audit must call _begin_action once"
    quick_arg = next((k.value for k in audit_calls[0].keywords if k.arg == "quick"), None)
    if quick_arg is None and len(audit_calls[0].args) > 1:
        quick_arg = audit_calls[0].args[1]
    if quick_arg is None:
        quick_arg = ast.Constant(CLIENT_QUICK_DEFAULT)

    params = [a.arg for a in run_audit.args.args[1:]]
    defaults = dict(zip(params[len(params) - len(run_audit.args.defaults):],
                        run_audit.args.defaults))

    labels = {}
    for node in ast.walk(init):
        if (isinstance(node, ast.Assign) and len(node.targets) == 1
                and _self_attr(node.targets[0])
                and isinstance(node.value, ast.Call)
                and ast.unparse(node.value.func).endswith("QPushButton")):
            labels[_self_attr(node.targets[0])] = _value(node.value.args[0], names)

    buttons = {}
    for node in ast.walk(init):
        if not (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
                and node.func.attr == "connect"):
            continue
        signal = node.func.value
        if not (isinstance(signal, ast.Attribute) and signal.attr == "clicked"):
            continue
        button = _self_attr(signal.value)
        for start in _calls(node, "self.run_audit"):
            bound = dict(names)
            bound.update({p: _value(d, names) for p, d in defaults.items()})
            bound.update({p: _value(a, names) for p, a in zip(params, start.args)})
            bound.update({k.arg: _value(k.value, names) for k in start.keywords})
            buttons[button] = (labels[button], _value(quick_arg, bound),
                               _value(begin_calls[0].args[0], bound))
    return buttons


# --- the wiring of main_window.py ---------------------------------------------

def test_the_audit_buttons_and_what_each_sends():
    buttons = _audit_buttons(MAIN_WINDOW)
    sent = {attr: (label, quick) for attr, (label, quick, _) in buttons.items()}
    # Turned by the fix: Run Quick Audit stays as it was, Run Full Audit
    # asks for an audit without --quick, which runs chkrootkit.
    assert sent == {"btn_audit": ("Run Quick Audit", True),
                    "btn_full_audit": ("Run Full Audit", False)}
    # Each shows its own progress text; the quick one is unchanged.
    assert buttons["btn_audit"][2] == "Running quick audit"
    assert "chkrootkit" in buttons["btn_full_audit"][2]


# --- the actions themselves (gui/audit_actions.py, Qt-free) -------------------

def test_the_gui_offers_a_quick_and_a_full_audit():
    from gui import audit_actions

    assert [(a.label, a.quick) for a in audit_actions.ACTIONS] == [
        ("Run Quick Audit", True), ("Run Full Audit", False)]
    assert audit_actions.ACTIONS == (audit_actions.QUICK, audit_actions.FULL)


def test_each_audit_action_has_its_own_texts():
    from gui import audit_actions

    for field in ("label", "progress", "name"):
        values = [getattr(a, field) for a in audit_actions.ACTIONS]
        assert len(set(values)) == len(values), field
    # The progress text says why the full audit takes longer.
    assert "chkrootkit" in audit_actions.FULL.progress
    assert "chkrootkit" not in audit_actions.QUICK.progress


# --- the reader above sees a broken wiring ------------------------------------

_WIRED = '''
from . import audit_actions


class W:
    def __init__(self):
        self.btn_q = QtWidgets.QPushButton(audit_actions.QUICK.label)
        self.btn_f = QtWidgets.QPushButton(audit_actions.FULL.label)
        self.btn_q.clicked.connect(lambda: asyncio.create_task(self.run_audit(audit_actions.QUICK)))
        self.btn_f.clicked.connect(lambda: asyncio.create_task(self.run_audit(audit_actions.FULL)))

    async def run_audit(self, action):
        self._begin_action(action.progress)
        meta = await self.client.audit(profile="desktop", quick=action.quick)
'''

_STAND_IN = SimpleNamespace(
    QUICK=SimpleNamespace(label="Q", quick=True, progress="q"),
    FULL=SimpleNamespace(label="F", quick=False, progress="f"),
)


@pytest.mark.parametrize(
    "source, expected",
    [
        (_WIRED, {"btn_q": ("Q", True, "q"), "btn_f": ("F", False, "f")}),
        (_WIRED.replace("quick=action.quick", "quick=True"),
         {"btn_q": ("Q", True, "q"), "btn_f": ("F", True, "f")}),
        (_WIRED.replace(", quick=action.quick", ""),
         {"btn_q": ("Q", CLIENT_QUICK_DEFAULT, "q"), "btn_f": ("F", CLIENT_QUICK_DEFAULT, "f")}),
        (_WIRED.replace("self.run_audit(audit_actions.FULL)", "self.run_audit(audit_actions.QUICK)"),
         {"btn_q": ("Q", True, "q"), "btn_f": ("F", True, "q")}),
        (_WIRED.replace(
            "        self.btn_f.clicked.connect(lambda: asyncio.create_task("
            "self.run_audit(audit_actions.FULL)))\n", ""),
         {"btn_q": ("Q", True, "q")}),
    ],
    ids=["wired", "run_audit-ignores-its-action", "quick-left-out",
         "full-button-starts-the-quick-action", "full-button-not-connected"],
)
def test_the_reader_reports_what_a_button_really_sends(source, expected):
    assert _audit_buttons(source, {"audit_actions": _STAND_IN}) == expected


# --- from the client to the script --------------------------------------------

@pytest.mark.parametrize("quick", [True, False], ids=["quick audit", "full audit"])
def test_the_quick_flag_reaches_the_script(quick, monkeypatch, tmp_path):
    """client.audit -> the daemon's Audit -> provision-security.sh audit [--quick].

    The script leaves chkrootkit out only with --quick
    (tests/bats/harden_fresh_steps.bats, "a quick audit and the scanners").
    """
    commands = []

    def fake_run(cmd, **kwargs):
        commands.append(cmd)
        return SimpleNamespace(returncode=0)

    async def allow(bus, action_id=auth.ACTION_ID):
        return True

    monkeypatch.setattr(auth, "require_authorization", allow)
    monkeypatch.setattr(backend.subprocess, "run", fake_run)
    monkeypatch.setattr(run_files, "LOG_BASE", str(tmp_path / "log"))
    monkeypatch.setattr(report_store, "REPORT_DIR", str(tmp_path / "reports"))
    monkeypatch.setattr(state_store, "STATE_DIR", str(tmp_path / "state"))
    monkeypatch.setattr(backend, "_report_path", lambda: str(tmp_path / "latest.md"))
    svc = linux_setupd.LinuxSetupService(bus=None)

    class Iface:
        """Stands in for the dbus-next proxy: hands the arguments to the daemon.

        Its signature is the proxy's (dbus_next/aio/proxy_object.py,
        method_fn(*args, flags=MessageFlag.NONE)).
        """

        async def call_audit(self, profile, quick_flag, flags=MessageFlag.NONE):
            return await svc.Audit.__wrapped__(svc, profile, quick_flag)

    client = BackendClient()
    client.iface = Iface()
    meta = asyncio.run(client.audit(profile="desktop", quick=quick))

    assert len(commands) == 1
    cmd = commands[0]
    assert cmd[0] == "bash" and cmd[1].endswith("scripts/provision-security.sh")
    assert cmd[2] == "audit"
    assert ("--quick" in cmd) is quick
    assert meta["mode"] == "audit" and meta["quick"] is quick
