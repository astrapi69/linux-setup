"""Pin tests for Issue #10 remaining findings (A3, A8).

RL-002: pin the FIXED behaviour.
"""

import os
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def test_a3_usb_validation_no_os_system(tmp_path, monkeypatch):
    """create_live_usb_dryrun.py validates USB target and uses subprocess list args."""
    # py_script/ has no __init__.py: a namespace package below the root (PEP 420).
    from py_script import create_live_usb_dryrun as m

    # is_removable_usb exists
    assert hasattr(m, "is_removable_usb"), "is_removable_usb() must be defined"

    # suggest_dd_command no longer references os.system
    source = Path(m.__file__).read_text()
    assert "os.system(" not in source, "os.system() must not be used for dd"
    assert "subprocess.run(" in source, "subprocess.run() must be used instead"


def test_a8_gui_html_escape(tmp_path, monkeypatch):
    """gui/main_window.py escapes rich text with html.escape."""
    source = (REPO_ROOT / "gui" / "main_window.py").read_text()
    assert "import html" in source, "html module must be imported"
    assert "html.escape(" in source, "html.escape() must be used for rich text"
