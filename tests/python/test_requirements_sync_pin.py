"""Fix test for issue #10 / D3: gui/requirements.txt synced with pyproject.toml.

RL-002 commit 2: flips the pin assertion - gui/requirements.txt now pins
PySide6>=6.8, matching pyproject.toml (likewise dbus-next>=0.2.3,
qasync>=0.27.1). GREEN after the fix commit.
"""

from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def test_requirements_pyside6_matches_pyproject():
    """Fixed: requirements.txt pins PySide6>=6.8, same as pyproject.toml."""
    reqs = (REPO_ROOT / "gui" / "requirements.txt").read_text(encoding="utf-8")
    assert "PySide6>=6.8" in reqs