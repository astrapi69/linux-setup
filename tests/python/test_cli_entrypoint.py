"""Tests for issue #110: the unified CLI must be installable.

backend must be importable as a package and pyproject must register the
linux-setup entry point.
"""

import sys
import tomllib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def test_backend_importable_as_package():
    sys.path.insert(0, str(REPO_ROOT))
    import backend.linux_setup_cli as cli

    assert hasattr(cli, "main")


def test_pyproject_registers_cli_entry_point():
    data = tomllib.loads((REPO_ROOT / "pyproject.toml").read_text(encoding="utf-8"))
    scripts = data["tool"]["poetry"]["scripts"]
    assert "linux-setup" in scripts
    assert "linux_setup_cli" in scripts["linux-setup"]


def test_pyproject_packages_backend():
    data = tomllib.loads((REPO_ROOT / "pyproject.toml").read_text(encoding="utf-8"))
    packages = data["tool"]["poetry"]["packages"]
    assert any(p.get("include") == "backend" for p in packages)


def test_cli_still_runs_as_plain_script():
    """python3 backend/linux_setup_cli.py plan must keep working."""
    import subprocess

    proc = subprocess.run(
        [sys.executable, str(REPO_ROOT / "backend" / "linux_setup_cli.py"), "config", "list"],
        capture_output=True, text=True, timeout=60,
        env={"HOME": str(REPO_ROOT / "_work" / "cli-test-home"), "PATH": "/usr/bin:/bin"},
    )
    assert proc.returncode == 0, proc.stderr
    assert "profile.default" in proc.stdout
