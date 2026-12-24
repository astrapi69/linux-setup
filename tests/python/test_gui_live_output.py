"""The window shows a run's output and its state while the run goes on (issue #221).

What the window does with a call that starts a run is decided in the
Qt-free module gui/run_progress.py and tested by running it in
test_run_progress.py. main_window.py needs PySide6, which CI does not
install, so here its wiring is read from its source with ast: every call of
the daemon that starts a run goes through MainWindow._follow, which hands
the call to run_progress.follow, sends the output to the output log,
disables the buttons that start a run until the call has ended and writes a
failed call into the output log; the output log and the finding cards share
a splitter.

gui.run_progress is imported inside the tests that need it, so that each
test of this file reports on its own while the module is missing.
"""

import ast
import importlib
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
MAIN_WINDOW = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
TREE = ast.parse(MAIN_WINDOW)

# The client's methods whose daemon method starts a script (gui/backend_client.py).
RUN_CALLS = ("audit", "harden", "fix", "process_check", "aide_check",
             "compliance_scan", "preview", "restore_backup")

# The window's handlers that lead to one of those calls, through the
# consent dialogs where there are some.
RUN_HANDLERS = {"run_audit", "run_process_check", "run_aide_check", "run_compliance_scan",
                "open_backups", "apply_all_safe", "_apply_all_fixes"}


def _methods():
    return {n.name: n for n in ast.walk(TREE)
            if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef))}


def _calls(root, function):
    """The calls under root whose function is written as `function`."""
    return [n for n in ast.walk(root) if isinstance(n, ast.Call) and ast.unparse(n.func) == function]


def _self_attr(node):
    """'x' for the expression self.x, else None."""
    if isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name) and node.value.id == "self":
        return node.attr
    return None


def _buttons():
    """{attribute: handler}: each QPushButton __init__ creates, and the method
    of the window its clicked signal starts (None when it starts none)."""
    init = _methods()["__init__"]
    buttons = {}
    for node in ast.walk(init):
        if (isinstance(node, ast.Assign) and len(node.targets) == 1
                and _self_attr(node.targets[0])
                and isinstance(node.value, ast.Call)
                and ast.unparse(node.value.func).endswith("QPushButton")):
            buttons[_self_attr(node.targets[0])] = None
    for node in ast.walk(init):
        if not (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
                and node.func.attr == "connect"):
            continue
        signal = node.func.value
        if not (isinstance(signal, ast.Attribute) and signal.attr == "clicked"):
            continue
        button = _self_attr(signal.value)
        for target in ast.walk(node.args[0]):
            handler = _self_attr(target)
            if handler is not None and handler in _methods():
                buttons[button] = handler
    return buttons


def test_every_call_that_starts_a_run_goes_through_follow():
    followed = {id(n) for call in _calls(TREE, "self._follow") for arg in call.args
                for n in ast.walk(arg)}
    for name in RUN_CALLS:
        calls = _calls(TREE, f"self.client.{name}")
        assert calls, f"the window never calls client.{name}"
        outside = [n.lineno for n in calls if id(n) not in followed]
        assert outside == [], f"client.{name} is called outside _follow (lines {outside})"


def test_each_follow_sends_the_output_to_the_output_log():
    calls = _calls(TREE, "self._follow")
    assert calls
    for call in calls:
        assert len(call.args) == 3, ast.unparse(call)
        assert ast.unparse(call.args[2]) == "self.append_output", ast.unparse(call)


def test_follow_hands_the_call_to_the_module_and_frees_the_buttons_however_it_ends():
    follow = _methods()["_follow"]
    assert isinstance(follow, ast.AsyncFunctionDef)
    body = follow.body
    if isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant):
        body = body[1:]
    # The buttons are disabled before the call starts ...
    assert ast.unparse(body[0]) == "self._set_busy(True)"
    tries = [s for s in body if isinstance(s, ast.Try)]
    assert len(tries) == 1
    attempt = tries[0]
    # ... the module follows the call, its status into the status line ...
    awaited = [n for n in ast.walk(ast.Module(body=attempt.body, type_ignores=[]))
               if isinstance(n, ast.Await)]
    assert [ast.unparse(a.value.func) for a in awaited] == ["run_progress.follow"]
    assert _calls(attempt, "run_progress.status_text")
    # ... a call that fails is written into the output log and passed on ...
    assert len(attempt.handlers) == 1
    handler = attempt.handlers[0]
    assert ast.unparse(handler.type) == "Exception"
    assert [ast.unparse(c) for c in _calls(handler, "self.append_output")] == [
        f"self.append_output(run_progress.failure_text({handler.name}))"]
    assert isinstance(handler.body[-1], ast.Raise) and handler.body[-1].exc is None
    # ... and the buttons come back however the call ends.
    assert [ast.unparse(s) for s in attempt.finalbody] == ["self._set_busy(False)"]


def test_set_busy_sets_each_button_as_the_module_decides():
    busy = _methods()["_set_busy"]
    loops = [n for n in ast.walk(busy) if isinstance(n, ast.For)]
    assert len(loops) == 1
    assert ast.unparse(loops[0].iter) == "run_progress.button_states(busy).items()"
    assert _calls(loops[0], f"getattr(self, {ast.unparse(loops[0].target.elts[0])}).setEnabled")


def test_the_module_knows_each_button_of_the_window():
    run_progress = importlib.import_module("gui.run_progress")
    buttons = _buttons()
    assert set(run_progress.RUN_BUTTONS) | set(run_progress.OTHER_BUTTONS) == set(buttons)
    # The buttons the module disables are those that start a run.
    starting = {b for b, handler in buttons.items() if handler in RUN_HANDLERS}
    assert set(run_progress.RUN_BUTTONS) == starting


@pytest.mark.parametrize("handler", ["run_audit", "_apply_harden", "_apply_fix", "_apply_fixes_loop"])
def test_an_action_that_runs_provision_starts_with_begin_action(handler):
    method = _methods()[handler]
    begins = _calls(method, "self._begin_action")
    follows = _calls(method, "self._follow")
    assert begins and follows
    assert begins[0].lineno < follows[0].lineno


def test_the_output_log_and_the_finding_cards_share_a_splitter():
    init = _methods()["__init__"]
    splitters = [n for n in ast.walk(init) if isinstance(n, ast.Assign)
                 and isinstance(n.value, ast.Call)
                 and ast.unparse(n.value.func).endswith("QSplitter")]
    assert len(splitters) == 1
    name = ast.unparse(splitters[0].targets[0])
    added = [ast.unparse(c.args[0]) for c in _calls(init, f"{name}.addWidget")]
    assert added == ["self.output_view", "self.scroll"]
    # The output log is no longer held to a fixed height.
    assert not _calls(init, "self.output_view.setMaximumHeight")
