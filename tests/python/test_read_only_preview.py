"""What a click starts, and when the GUI asks first (issues #86, #88).

An action that changes the machine (Apply Fix, Apply All Fixes, Apply All
Safe Fixes, a restore, a change of a system setting) always shows what it
will change and asks before anything runs (issue #86); no setting may
switch that off. An action that changes no configuration (the two audits,
the process check, the AIDE check, the compliance scan) is what the user
setting consent.preview_readonly is about (issue #88).

main_window.py and settings_dialog.py need PySide6, which CI does not
install, so their wiring is read from the source with ast.
"""

import ast
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
MAIN_WINDOW = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
SETTINGS_DIALOG = (REPO_ROOT / "gui" / "settings_dialog.py").read_text(encoding="utf-8")

# The buttons of the actions that change no configuration.
READ_ONLY_BUTTONS = ("btn_audit", "btn_full_audit", "btn_processes", "btn_aide", "btn_compliance")

# The client calls that change the machine.
CHANGING_CALLS = {"self.client.fix", "self.client.harden",
                  "self.client.restore_backup", "self.client.set_settings"}

# The calls that show a modal dialog and wait for the user's answer.
MODALS = {"question", "exec"}


def _methods(tree):
    return {n.name: n for n in ast.walk(tree)
            if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef))}


def _calls(root):
    return [n for n in ast.walk(root) if isinstance(n, ast.Call)]


def _self_attr(node):
    """'x' for the expression self.x, else None."""
    if isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name) and node.value.id == "self":
        return node.attr
    return None


# --- what a click on a read-only button does ---------------------------------

def _click_slots(tree):
    """{button attribute: the slot its clicked signal is connected to}."""
    slots = {}
    for node in ast.walk(_methods(tree)["__init__"]):
        if (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
                and node.func.attr == "connect"
                and isinstance(node.func.value, ast.Attribute)
                and node.func.value.attr == "clicked"):
            slots[_self_attr(node.func.value.value)] = node.args[0]
    return slots


def _started(node):
    """The method a start runs: self.x(...), lambda: self.x(...) or self.x."""
    if isinstance(node, ast.Lambda):
        node = node.body
    if isinstance(node, ast.Call):
        node = node.func
    return _self_attr(node)


def _what_a_click_does(src):
    """{read-only button: what its click does}.

    ("at once", method) when the slot is lambda: asyncio.create_task(self.method(...));
    ("asks first", method, action) when it is
    lambda: self._start_read_only("<action>", <start of self.method>);
    ("other", <slot source>) for anything else.
    """
    result = {}
    for button, slot in _click_slots(ast.parse(src)).items():
        if button not in READ_ONLY_BUTTONS:
            continue
        body = slot.body if isinstance(slot, ast.Lambda) else None
        if (isinstance(body, ast.Call) and ast.unparse(body.func) == "asyncio.create_task"
                and len(body.args) == 1):
            result[button] = ("at once", _started(body.args[0]))
        elif (isinstance(body, ast.Call) and ast.unparse(body.func) == "self._start_read_only"
                and len(body.args) == 2 and isinstance(body.args[0], ast.Constant)):
            result[button] = ("asks first", _started(body.args[1]), body.args[0].value)
        else:
            result[button] = ("other", ast.unparse(slot))
    return result


def test_what_a_click_on_a_read_only_button_does():
    # Turned by issue #88: each goes through _start_read_only, which asks
    # first while consent.preview_readonly is on, with its own action.
    assert _what_a_click_does(MAIN_WINDOW) == {
        "btn_audit": ("asks first", "run_audit", "quick_audit"),
        "btn_full_audit": ("asks first", "run_audit", "full_audit"),
        "btn_processes": ("asks first", "run_process_check", "process_check"),
        "btn_aide": ("asks first", "run_aide_check", "aide_check"),
        "btn_compliance": ("asks first", "run_compliance_scan", "compliance_scan"),
    }


def _button_labels(src):
    """{button attribute: its text}, for a text written out or an audit action's label."""
    from gui import audit_actions

    labels = {}
    for node in ast.walk(_methods(ast.parse(src))["__init__"]):
        if (isinstance(node, ast.Assign) and len(node.targets) == 1
                and _self_attr(node.targets[0]) and isinstance(node.value, ast.Call)
                and ast.unparse(node.value.func).endswith("QPushButton")):
            arg = node.value.args[0]
            if isinstance(arg, ast.Constant):
                labels[_self_attr(node.targets[0])] = arg.value
            else:
                labels[_self_attr(node.targets[0])] = {
                    "audit_actions.QUICK.label": audit_actions.QUICK.label,
                    "audit_actions.FULL.label": audit_actions.FULL.label,
                }[ast.unparse(arg)]
    return labels


def test_each_preview_dialog_is_titled_as_the_button_that_opens_it():
    from gui import consent_logic

    labels = _button_labels(MAIN_WINDOW)
    for button, (_how, _method, action) in _what_a_click_does(MAIN_WINDOW).items():
        assert consent_logic.READ_ONLY[action].title == labels[button]


def test_the_preview_is_asked_for_at_each_click_and_only_for_a_read_only_action():
    tree = ast.parse(MAIN_WINDOW)
    methods = _methods(tree)
    start = methods["_start_read_only"]
    # A sync slot: the modal dialog must not run in an async task (#122).
    assert isinstance(start, ast.FunctionDef)
    # The settings are read at the click, not kept from an earlier one.
    gates = [c for c in _calls(start) if ast.unparse(c.func) == "consent_logic.asks_first"]
    assert [ast.unparse(c) for c in gates] == [
        "consent_logic.asks_first(action, self.client.user_settings())"]
    # The dialog is shown only behind that gate, and a no returns before the start.
    gate = start.body[-2]
    assert isinstance(gate, ast.If) and gate.test is gates[0]
    assert any(isinstance(c.func, ast.Attribute) and c.func.attr == "question"
               for c in _calls(gate))
    assert isinstance(gate.body[-1], ast.If) and isinstance(gate.body[-1].body[-1], ast.Return)
    assert ast.unparse(start.body[-1]) == "asyncio.create_task(start())"
    # No other place of the GUI asks the gate.
    for path in sorted((REPO_ROOT / "gui").glob("*.py")):
        if path.name == "consent_logic.py":
            continue
        tree = ast.parse(path.read_text(encoding="utf-8"))
        for method in _methods(tree).values():
            if path.name == "main_window.py" and method.name == "_start_read_only":
                continue
            assert "asks_first" not in ast.unparse(method), f"{path.name}: {method.name}"


def test_the_read_only_actions_call_no_client_method_that_changes_the_machine():
    methods = _methods(ast.parse(MAIN_WINDOW))
    for name in ("run_audit", "run_process_check", "run_aide_check", "run_compliance_scan"):
        called = {ast.unparse(c.func) for c in _calls(methods[name])}
        assert called & CHANGING_CALLS == set(), name


# --- an action that changes the machine always asks first ---------------------

def _unconditional_modal_line(method):
    """The line of the first modal dialog the method always shows, or None.

    A dialog counts when a top-level statement of the method shows it: as
    the statement itself (confirm = ...question(...)) or in the test of a
    top-level if (if not dlg.exec(): ...). A dialog in the body of an if,
    a loop or a try may be left out on some way through the method.
    """
    for stmt in method.body:
        if isinstance(stmt, ast.If):
            where = stmt.test
        elif isinstance(stmt, (ast.Assign, ast.AnnAssign, ast.Expr)):
            where = stmt.value
        else:
            continue
        for call in _calls(where):
            if isinstance(call.func, ast.Attribute) and call.func.attr in MODALS:
                return call.lineno
    return None


def _consent_problems(src):
    """(changing methods, problems) of a source.

    A changing method is one that calls the client to change the machine.
    Every method that starts one must first show a modal dialog on every
    way through it, start it only after that, and return before the start
    when the answer is no (a return between the two).
    """
    methods = _methods(ast.parse(src))
    changing = sorted(name for name, node in methods.items()
                      if {ast.unparse(c.func) for c in _calls(node)} & CHANGING_CALLS)
    problems = []
    for name in changing:
        for caller_name, caller in methods.items():
            starts = [c for c in _calls(caller) if ast.unparse(c.func) == f"self.{name}"]
            if not starts:
                continue
            modal = _unconditional_modal_line(caller)
            if modal is None:
                problems.append(f"{caller_name} starts {name} without asking first")
                continue
            for start in starts:
                if start.lineno <= modal:
                    problems.append(f"{caller_name} starts {name} before it asks")
                elif not any(isinstance(n, ast.Return) and modal <= n.lineno < start.lineno
                             for n in ast.walk(caller)):
                    problems.append(f"{caller_name} starts {name} whatever the answer is")
    return changing, problems


@pytest.mark.parametrize(
    "source, expected_changing",
    [
        (MAIN_WINDOW, {"_apply_fix", "_apply_fixes_loop", "_apply_harden", "_restore_backup"}),
        (SETTINGS_DIALOG, {"_apply_system"}),
    ],
    ids=["main window", "settings dialog"],
)
def test_every_action_that_changes_the_machine_asks_first(source, expected_changing):
    # No setting can take this away: the dialog is shown on every way
    # through the method that starts the change (issue #86).
    changing, problems = _consent_problems(source)
    assert expected_changing <= set(changing)
    assert problems == []


# --- the reader above sees a broken consent -----------------------------------

_ASKS = '''
class W:
    def __init__(self):
        self.btn.clicked.connect(lambda: self._confirm("x"))

    def _confirm(self, fix_id):
        confirm = QtWidgets.QMessageBox.question(self, "Confirm", "text")
        if confirm != Yes:
            return
        asyncio.create_task(self._apply(fix_id))

    async def _apply(self, fix_id):
        await self.client.fix(fix_id)
'''


@pytest.mark.parametrize(
    "source, expected",
    [
        (_ASKS, []),
        (_ASKS.replace(
            '        confirm = QtWidgets.QMessageBox.question(self, "Confirm", "text")\n'
            '        if confirm != Yes:\n'
            '            return\n',
            '        if self.client.user_settings()["consent.preview_readonly"]:\n'
            '            confirm = QtWidgets.QMessageBox.question(self, "Confirm", "text")\n'
            '            if confirm != Yes:\n'
            '                return\n'),
         ["_confirm starts _apply without asking first"]),
        (_ASKS.replace(
            '        confirm = QtWidgets.QMessageBox.question(self, "Confirm", "text")\n',
            '        asyncio.create_task(self._apply(fix_id))\n'
            '        confirm = QtWidgets.QMessageBox.question(self, "Confirm", "text")\n'),
         ["_confirm starts _apply before it asks"]),
        (_ASKS.replace('        if confirm != Yes:\n            return\n', ''),
         ["_confirm starts _apply whatever the answer is"]),
        (_ASKS.replace('lambda: self._confirm("x")', 'lambda: asyncio.create_task(self._apply("x"))'),
         ["__init__ starts _apply without asking first"]),
    ],
    ids=["asks", "dialog-behind-a-setting", "change-before-dialog",
         "answer-not-checked", "button-starts-the-change"],
)
def test_the_reader_sees_a_change_that_does_not_ask_first(source, expected):
    assert _consent_problems(source) == (["_apply"], expected)
