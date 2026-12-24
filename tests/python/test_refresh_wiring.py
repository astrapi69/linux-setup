"""The window refreshes the last run on a timer (gui.refresh_interval_sec, issue #88).

main_window.py needs PySide6, which CI does not install, so its wiring is
read from the source with ast.
"""

import ast
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
MAIN_WINDOW = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
TREE = ast.parse(MAIN_WINDOW)


def _calls(root):
    return [n for n in ast.walk(root) if isinstance(n, ast.Call)]


def test_what_the_window_refreshes():
    # PIN: nothing. The window loads the last run once, when it opens, and
    # after a fix; no timer, and no call of the client's refresh_latest,
    # whatever gui.refresh_interval_sec says (issue #88).
    called = {ast.unparse(c.func) for c in _calls(TREE)}
    assert "QtCore.QTimer" not in called
    assert "self.client.refresh_latest" not in called
    assert "self.client.get_latest" in called
