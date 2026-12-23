"""Pin: the GUI must handle daemon connection failures gracefully.

PySide6/qasync are not installed in CI, so this is a source pin:
connect() must be wrapped and the user must get actionable guidance
instead of a qasync 'Event loop stopped before Future completed' crash.
"""

from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def test_gui_connect_is_guarded_with_user_guidance():
    src = (REPO_ROOT / "gui" / "app.py").read_text(encoding="utf-8")
    connect_idx = src.index("await client.connect()")
    # a try must precede the connect call
    assert src.rindex("try:", 0, connect_idx) < connect_idx
    assert "except Exception" in src
    assert "QMessageBox" in src
    assert "provision-security.sh harden" in src, "must tell the user how to deploy the daemon"
    # The manual start runs the module from the installed tree, as the unit does.
    assert "cd /usr/local/lib/linux-setup" in src, "must offer the manual daemon start"
    assert "-m backend.linux_setupd" in src, "must offer the manual daemon start"
