"""Tests for issue #122: no blocking modal dialogs inside async tasks.

Under qasync, a modal .exec() (or question/getItem/information/warning)
inside a coroutine spins a nested Qt event loop and re-enters running
tasks -> RuntimeError crash. Modal dialogs must run in sync context,
handed over via QTimer.singleShot from async code.
"""

import ast
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]

BLOCKING = {"exec", "question", "getItem", "information", "warning", "critical", "getText"}


def _modal_calls_in_async(tree):
    offenders = []
    for node in ast.walk(tree):
        if isinstance(node, ast.AsyncFunctionDef):
            for sub in ast.walk(node):
                if isinstance(sub, ast.Call) and isinstance(sub.func, ast.Attribute):
                    if sub.func.attr in BLOCKING:
                        offenders.append(f"{node.name}:{sub.lineno} .{sub.func.attr}()")
    return offenders


def test_main_window_has_no_modals_in_async_defs():
    src = (REPO_ROOT / "gui" / "main_window.py").read_text(encoding="utf-8")
    offenders = _modal_calls_in_async(ast.parse(src))
    assert offenders == [], f"blocking modals inside async tasks: {offenders}"


def test_settings_dialog_has_no_modals_in_async_defs():
    src = (REPO_ROOT / "gui" / "settings_dialog.py").read_text(encoding="utf-8")
    offenders = _modal_calls_in_async(ast.parse(src))
    assert offenders == [], f"blocking modals inside async tasks: {offenders}"


def test_async_to_sync_handover_uses_qtimer():
    for name in ("main_window.py", "settings_dialog.py"):
        src = (REPO_ROOT / "gui" / name).read_text(encoding="utf-8")
        assert "QTimer.singleShot" in src, f"{name} must hand over to sync context via QTimer"
