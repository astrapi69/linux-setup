"""The window refreshes the last run on a timer (gui.refresh_interval_sec, issue #88).

gui/refresh_logic.py decides when a refresh starts and what its answer
shows; the window only wires a QTimer to it. main_window.py needs PySide6,
which CI does not install, so its wiring is read from the source with ast.

gui.refresh_logic is imported inside the test that needs it, so that each
test of this file reports on its own while the module is missing.
"""

import ast
import importlib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
MAIN_WINDOW = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
TREE = ast.parse(MAIN_WINDOW)

WAITING = "QtWidgets.QApplication.activeModalWidget() is not None"


def _methods():
    return {n.name: n for n in ast.walk(TREE)
            if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef))}


def _calls(root):
    return [n for n in ast.walk(root) if isinstance(n, ast.Call)]


def _body(method):
    """The method's statements without its docstring."""
    body = method.body
    if isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant):
        return body[1:]
    return body


def _texts(statements):
    return [ast.unparse(s) for s in statements]


def _line_of(method, text):
    """The line of the statement of method whose source is text."""
    found = [s.lineno for s in ast.walk(method)
             if isinstance(s, ast.stmt) and ast.unparse(s) == text]
    assert len(found) == 1, (text, found)
    return found[0]


def test_what_the_window_refreshes():
    called = {ast.unparse(c.func) for c in _calls(TREE)}
    assert "QtCore.QTimer" in called
    assert "self.client.refresh_latest" in called
    assert "self.client.get_latest" in called


def test_the_module_offers_what_the_window_asks():
    refresh_logic = importlib.import_module("gui.refresh_logic")
    for name in ("set_busy", "run_ended", "loaded", "tick", "answered"):
        assert callable(getattr(refresh_logic.Refresher, name)), name
    assert callable(refresh_logic.interval_ms)


def test_the_window_holds_a_timer_that_ticks_the_refresh():
    init = _methods()["__init__"]
    made = _line_of(init, "self._refresher = refresh_logic.Refresher()")
    timer = _line_of(init, "self._refresh_timer = QtCore.QTimer(self)")
    connected = _line_of(init, "self._refresh_timer.timeout.connect(self._refresh_tick)")
    started = _line_of(init, "self._restart_refresh_timer()")
    loads = _line_of(init, "asyncio.create_task(self.load_latest())")
    # The module is there before the first load tells it what the window shows.
    assert made < timer < connected < started < loads


def test_the_interval_is_the_setting_read_at_each_tick_and_after_the_settings_dialog():
    methods = _methods()
    assert _texts(_body(methods["_restart_refresh_timer"])) == [
        "self._refresh_timer.start(refresh_logic.interval_ms(self.client.user_settings()))"]
    tick = _texts(_body(methods["_refresh_tick"]))
    assert tick[:2] == [
        "interval = refresh_logic.interval_ms(self.client.user_settings())",
        "if self._refresh_timer.interval() != interval:\n    self._refresh_timer.start(interval)",
    ]
    settings = _texts(_body(methods["open_settings"]))
    assert settings[-2].startswith("SettingsDialog(self.client, self).exec()")
    assert settings[-1] == "self._restart_refresh_timer()"


def test_a_tick_starts_a_refresh_only_when_the_module_says_so():
    tick = _texts(_body(_methods()["_refresh_tick"]))
    assert tick[2:] == [
        f"token = self._refresher.tick({WAITING})",
        "if token is not None:\n    asyncio.create_task(self._refresh(token))",
    ]
    assert isinstance(_methods()["_refresh_tick"], ast.FunctionDef)


def test_a_refresh_asks_for_no_password_and_the_module_decides_what_it_shows():
    refresh = _methods()["_refresh"]
    assert isinstance(refresh, ast.AsyncFunctionDef)
    awaited = [ast.unparse(n.value) for n in ast.walk(refresh) if isinstance(n, ast.Await)]
    assert awaited == ["self.client.refresh_latest()", "self.load_latest(reply)"]
    body = _texts(_body(refresh))
    assert body[0] == "reply = error = None"
    assert body[2:] == [
        f"show, line = self._refresher.answered(token, reply, error, {WAITING})",
        "if line:\n    self.append_output(line)",
        "if show:\n    await self.load_latest(reply)",
    ]
    # The call without a prompt is made here and nowhere else in the window.
    callers = {name for name, method in _methods().items()
               if any(ast.unparse(c.func) == "self.client.refresh_latest" for c in _calls(method))}
    assert callers == {"_refresh"}


def test_the_window_tells_the_module_when_a_run_goes_on_and_ends():
    methods = _methods()
    busy = _body(methods["_set_busy"])
    assert ast.unparse(busy[0]) == "self._refresher.set_busy(busy)"
    assert _texts(_body(methods["_run_ended"]))[-1] == "self._refresher.run_ended(run)"


def test_the_window_tells_the_module_which_last_run_it_shows():
    load = _methods()["load_latest"]
    assert [a.arg for a in load.args.args] == ["self", "data"]
    assert _texts(load.args.defaults) == ["None"]
    attempt = [s for s in _body(load) if isinstance(s, ast.Try)][0]
    steps = _texts(attempt.body)
    # A refresh hands over its answer; without one, the window asks.
    assert steps[0] == "if data is None:\n    data = await self.client.get_latest()"
    # Told only after the run is shown, never for an answer with an error.
    assert steps[-1] == "self._refresher.loaded(data)"
    assert steps[1].startswith("if data.get('error'):") and steps[1].endswith("return")


def test_the_timer_stops_with_the_window():
    close = _methods()["closeEvent"]
    assert _texts(_body(close)) == ["self._refresh_timer.stop()", "super().closeEvent(event)"]
