"""What the window does when a run it started has ended (issue #88).

Every daemon call that starts a run goes through the window's _follow
(issue #221). main_window.py needs PySide6, which CI does not install, so
its wiring is read from the source with ast.
"""

import ast
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
MAIN_WINDOW = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")

# The BackendClient methods whose calls the window follows with _follow.
FOLLOWED = {"audit", "harden", "fix", "process_check", "aide_check",
            "compliance_scan", "restore_backup", "preview"}


def _methods(tree):
    return {n.name: n for n in ast.walk(tree)
            if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef))}


def _calls(root):
    return [n for n in ast.walk(root) if isinstance(n, ast.Call)]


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


def test_what_the_end_of_a_run_does():
    # PIN: nothing. No notification, and no report is opened, whatever
    # notifications.enabled and report.auto_open say (issue #88).
    tree = ast.parse(MAIN_WINDOW)
    assert "_run_ended" not in _methods(tree)
    called = {ast.unparse(c.func) for c in _calls(tree)}
    assert not {c for c in called if "openUrl" in c or "notify" in c}
    assert all(keywords == [] for _, _, keywords in _follow_calls(MAIN_WINDOW))
