"""Pin test for issue #10 / D3: gui/requirements.txt drifts against pyproject.toml.

RL-002 commit 1: pins today's (defective) behaviour — gui/requirements.txt
pins PySide6>=6.6 while pyproject.toml requires PySide6>=6.8 (likewise
dbus-next>=0.2 vs >=0.2.3, qasync>=0.23.0 vs >=0.27.1). The test asserts the
outdated lower bound in requirements.txt; it is GREEN on today's code
(that is the pin). The fix commit synchronises requirements.txt and flips
the assertion to the pyproject value.
"""

from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def test_pin_requirements_pyside6_lower_bound():
    """Today: requirements.txt still pins the outdated PySide6>=6.6."""
    reqs = (REPO_ROOT / "gui" / "requirements.txt").read_text(encoding="utf-8")
    # PIN: outdated lower bound, drift vs pyproject.toml (>=6.8).
    assert "PySide6>=6.6" in reqs