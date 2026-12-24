"""What the window does when a run it started has ended (issue #88).

Every daemon call that starts a run goes through the window's _follow
(issue #221), so the end of that call is the end of the run.
gui/run_end_logic.py decides what the end shows, from the user settings
read at that moment, and gui/desktop_notify.py sends the notification.
main_window.py needs PySide6, which CI does not install, so its wiring is
read from the source with ast.

gui.run_end_logic is imported inside the test that needs it, so that each
test of this file reports on its own while the module is missing.
"""

import ast
import importlib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
MAIN_WINDOW = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
TREE = ast.parse(MAIN_WINDOW)

# The BackendClient methods whose calls the window follows with _follow.
FOLLOWED = {"audit", "harden", "fix", "process_check", "aide_check",
            "compliance_scan", "restore_backup", "preview"}

END_OF_A_FIX_BATCH = "self._run_ended('fix', run_end_logic.batch_line(outcomes), started)"


def _methods(tree):
    return {n.name: n for n in ast.walk(tree)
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


def _follow_calls(src):
    """[(method, client method, keyword names)] of every self._follow(...) call."""
    found = []
    for name, method in _methods(ast.parse(src)).items():
        for call in _calls(method):
            if ast.unparse(call.func) != "self._follow" or len(call.args) < 2:
                continue
            started = call.args[1]
            client = None
            if isinstance(started, ast.Call):
                text = ast.unparse(started.func)
                if text.startswith("self.client."):
                    client = text[len("self.client."):]
            found.append((name, client, sorted(k.arg for k in call.keywords)))
    return found


def test_the_window_follows_these_client_calls():
    calls = _follow_calls(MAIN_WINDOW)
    assert {client for _, client, _ in calls} == FOLLOWED, calls


def test_each_followed_call_is_a_run_or_named_as_none():
    run_end_logic = importlib.import_module("gui.run_end_logic")
    assert FOLLOWED == set(run_end_logic.RUNS) | set(run_end_logic.NOT_RUNS)


def test_follow_reports_the_end_of_the_run_however_the_call_ends():
    follow = _methods(TREE)["_follow"]
    assert [a.arg for a in follow.args.args] == ["self", "label", "call", "on_text", "ends_run"]
    assert _texts(follow.args.defaults) == ["True"]
    body = _body(follow)
    tries = [i for i, s in enumerate(body) if isinstance(s, ast.Try)]
    assert len(tries) == 1
    before, attempt, after = body[:tries[0]], body[tries[0]], body[tries[0] + 1:]
    assert {"run = run_end_logic.run_of(call)", "started = time.time()"} <= set(_texts(before))
    assert ast.unparse(attempt.body[0]).startswith("reply = await run_progress.follow(")
    # A call that raised ends the run with its error ...
    handler = attempt.handlers[0]
    assert (f"if ends_run:\n    self._run_ended(run, run_end_logic.outcome_line(run, "
            f"error={handler.name}), started)") in _texts(handler.body)
    # ... one that returned with its reply, which _follow then returns.
    assert _texts(after) == [
        "if ends_run:\n    self._run_ended(run, run_end_logic.outcome_line(run, reply), started)",
        "return reply",
    ]


def test_only_apply_all_fixes_reports_the_end_itself():
    with_keywords = {(name, tuple(keywords)) for name, _, keywords in _follow_calls(MAIN_WINDOW)
                     if keywords}
    assert with_keywords == {("_apply_fixes_loop", ("ends_run",))}
    loop = _methods(TREE)["_apply_fixes_loop"]
    follows = [c for c in _calls(loop) if ast.unparse(c.func) == "self._follow"]
    assert follows
    assert all(_texts(k.value for k in c.keywords) == ["False"] for c in follows)


def test_apply_all_fixes_reports_its_end_once_after_its_last_fix():
    loop = _methods(TREE)["_apply_fixes_loop"]
    body = _body(loop)
    top = _texts(body)
    assert top.count(END_OF_A_FIX_BATCH) == 1
    at = top.index(END_OF_A_FIX_BATCH)
    assert "started = time.time()" in top[:at]
    assert any(isinstance(s, ast.For) for s in body[:at])
    # Reached on every way through the loop: no return before it.
    assert not any(isinstance(n, ast.Return) for s in body[:at] for n in ast.walk(s))
    ended = [c for c in _calls(TREE) if ast.unparse(c.func) == "self._run_ended"]
    assert len(ended) == 3  # _follow: returned, raised; Apply All Fixes: its batch


def test_the_end_of_a_run_is_decided_by_the_module_from_the_settings_read_then():
    ended = _methods(TREE)["_run_ended"]
    # Sync: it starts the notification as a task of its own and waits for nothing.
    assert isinstance(ended, ast.FunctionDef)
    assert [a.arg for a in ended.args.args] == ["self", "run", "line", "started"]
    body = _texts(_body(ended))
    assert body[0] == "settings = self.client.user_settings()"
    assert ("if run_end_logic.notifies(run, settings):\n"
            "    asyncio.create_task(self._notify(line))") in body
    assert "path = run_end_logic.user_report_path(run_end_logic.home_of(os.getuid()))" in body
    assert ("opens, note = run_end_logic.report_to_open(run, settings, path, "
            "run_end_logic.report_state(path), started)") in body
    assert "if note:\n    self.append_output(note)" in body


def test_the_report_opened_is_the_users_copy_and_only_when_the_module_says_so():
    ended = _methods(TREE)["_run_ended"]
    opening = [s for s in _body(ended) if isinstance(s, ast.If)
               and "openUrl" in ast.unparse(s.test)]
    assert len(opening) == 1
    # if opens and not openUrl(...): the window opens only what the module allows.
    test = opening[0].test
    assert isinstance(test, ast.BoolOp) and isinstance(test.op, ast.And)
    first, second = test.values
    assert ast.unparse(first) == "opens"
    assert isinstance(second, ast.UnaryOp) and isinstance(second.op, ast.Not)
    assert ast.unparse(second.operand) == (
        "QtGui.QDesktopServices.openUrl(QtCore.QUrl.fromLocalFile(path))")
    # The path is assigned once, from the user's home, never from a reply.
    assigned = [ast.unparse(n.value) for n in ast.walk(ended)
                if isinstance(n, ast.Assign) and "path" in _texts(n.targets)]
    assert assigned == ["run_end_logic.user_report_path(run_end_logic.home_of(os.getuid()))"]


def test_the_notification_goes_through_desktop_notify_and_a_failure_into_the_log():
    notify = _methods(TREE)["_notify"]
    assert isinstance(notify, ast.AsyncFunctionDef)
    assert [a.arg for a in notify.args.args] == ["self", "line"]
    assert _texts(_body(notify)) == [
        "problem = await desktop_notify.notify(line)",
        "if problem:\n    self.append_output(problem)",
    ]


def test_the_window_notifies_and_opens_only_at_the_end_of_a_run():
    where = {}
    for name, method in _methods(TREE).items():
        for call in _calls(method):
            function = ast.unparse(call.func)
            if ("openUrl" in function or function.endswith(".notify")
                    or function in ("self._notify", "self._run_ended")):
                where.setdefault(function, set()).add(name)
    assert where == {
        "QtGui.QDesktopServices.openUrl": {"_run_ended"},
        "desktop_notify.notify": {"_notify"},
        "self._notify": {"_run_ended"},
        "self._run_ended": {"_follow", "_apply_fixes_loop"},
    }
