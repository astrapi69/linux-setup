"""One way to install the security stack: provision-security.sh harden.

make install-stack runs harden, as make harden does, and the stack
installer that chained the single installers is gone: no tracked file
names it. The TUI's install entry is tested in
tests/bats/tui_install_stack.bats.

make -n prints the commands of a target without running them (GNU make
manual, "Instead of Executing Recipes"); the Makefile's own $(shell pwd) is
the one command it runs.
"""

import os
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]

# The name of the removed script, put together here so that this file does
# not name it itself.
REMOVED = "install-security" + ".sh"

# The release history keeps the names of its time: CHANGELOG.md is written
# for a release, not by a change.
HISTORY = {"CHANGELOG.md"}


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


def tracked_files():
    result = subprocess.run(
        ["git", "ls-files", "-z"],
        cwd=REPO_ROOT,
        capture_output=True,
        text=True,
        timeout=60,
        check=True,
    )
    return [name for name in result.stdout.split("\0") if name]


def test_make_install_stack_runs_harden_as_make_harden_does():
    harden = f"sudo bash {REPO_ROOT}/scripts/provision-security.sh harden --profile desktop"
    assert make_dry_run("harden") == [harden]
    assert make_dry_run("install-stack") == [harden]


def test_the_stack_installer_is_gone_and_no_tracked_file_names_it():
    assert not (REPO_ROOT / "scripts" / REMOVED).exists()
    files = tracked_files()
    # The search below passes on an empty list without looking at anything.
    assert "Makefile" in files
    hits = []
    for name in files:
        if name in HISTORY:
            continue
        try:
            text = (REPO_ROOT / name).read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            continue
        for number, line in enumerate(text.splitlines(), start=1):
            if REMOVED in line:
                hits.append(f"{name}:{number}: {line.strip()}")
    assert hits == []
