"""How make install-stack installs the security stack.

Pins today's behaviour: make install-stack runs the stack installer that
chains the single installers, while make harden runs
provision-security.sh harden, and the Makefile and the TUI name the stack
installer. The change to one installation path turns these assertions.

make -n prints the commands of a target without running them (GNU make
manual, "Instead of Executing Recipes"); the Makefile's own $(shell pwd) is
the one command it runs.
"""

import os
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]

STACK_INSTALLER = "install-security.sh"


def make_dry_run(target):
    """The commands make would run for <target>, one per line. PWD names the
    repository, so that the Makefile's $(shell pwd) prints this path."""
    result = subprocess.run(
        ["make", "--no-print-directory", "-n", target],
        cwd=REPO_ROOT,
        env={**os.environ, "PWD": str(REPO_ROOT)},
        capture_output=True,
        text=True,
        timeout=60,
        check=True,
    )
    return result.stdout.splitlines()


def test_make_install_stack_runs_the_stack_installer_and_make_harden_runs_harden():
    harden = f"sudo bash {REPO_ROOT}/scripts/provision-security.sh harden --profile desktop"
    assert make_dry_run("harden") == [harden]
    assert make_dry_run("install-stack") == [f"sudo bash {REPO_ROOT}/scripts/{STACK_INSTALLER}"]


def test_the_stack_installer_is_there_and_the_makefile_and_the_tui_name_it():
    assert (REPO_ROOT / "scripts" / STACK_INSTALLER).is_file()
    assert STACK_INSTALLER in (REPO_ROOT / "Makefile").read_text(encoding="utf-8")
    tui = (REPO_ROOT / "scripts" / "linux-setup-ui.sh").read_text(encoding="utf-8")
    assert STACK_INSTALLER in tui
