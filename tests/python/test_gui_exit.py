"""How the GUI ends when its window is closed.

gui/app.py's main() runs the coroutine run() to its end: run() shows the
window and returns once the window is no longer visible, which it notices
at its next look, up to 0.1 s after the window closed. Qt's default ends
the application as soon as the last window closes
(QGuiApplication.quitOnLastWindowClosed). qasync's run_until_complete then
finds run() unfinished and raises "Event loop stopped before Future
completed.": the GUI ended with a traceback and exit status 1. main()
therefore switches that default off, and the loop stops when run() has
returned.

PySide6 and qasync are not installed in CI, so this reads the source, as
tests/python/test_gui_startup.py does.
"""

import ast
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def _main():
    tree = ast.parse((REPO_ROOT / "gui" / "app.py").read_text(encoding="utf-8"))
    return next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "main")


def _application_name(main):
    """The name main() gives the QApplication it creates."""
    for node in ast.walk(main):
        if (isinstance(node, ast.Assign) and isinstance(node.value, ast.Call)
                and isinstance(node.value.func, ast.Attribute)
                and node.value.func.attr == "QApplication"):
            return node.targets[0].id
    raise AssertionError("main() creates no QApplication")


def _calls(main, owner, method):
    """The calls owner.method(...) in main(), in the order of their lines."""
    found = [node for node in ast.walk(main)
             if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
             and node.func.attr == method and isinstance(node.func.value, ast.Name)
             and node.func.value.id == owner]
    return sorted(found, key=lambda node: node.lineno)


def test_main_runs_the_coroutine_run_to_its_end():
    main = _main()
    runs = _calls(main, "loop", "run_until_complete")
    assert len(runs) == 1
    assert ast.unparse(runs[0].args[0]) == "run()"


def test_main_keeps_qt_from_quitting_when_the_last_window_closes():
    # run() ends the program once the window is closed; main() switches
    # Qt's default off before the loop runs, so the application does not
    # quit under run().
    main = _main()
    switches = _calls(main, _application_name(main), "setQuitOnLastWindowClosed")
    assert [ast.unparse(call.args[0]) for call in switches] == ["False"]
    run = _calls(main, "loop", "run_until_complete")[0]
    assert switches[0].lineno < run.lineno
