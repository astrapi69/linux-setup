"""How systemd starts the daemon (issue #146).

The command of the canonical unit (security/systemd/linux-setupd.service)
must get the daemon past every import in a tree laid out like the
installed one. harden installs that tree at /usr/local/lib/linux-setup,
the backend below it (scripts/provision-security.sh). The test copies
backend/ into a temporary tree of that layout and runs the unit's
ExecStart= there, with this interpreter in place of the tree's venv and in
the unit's WorkingDirectory=, which is the root directory when the unit
sets none (systemd.exec(5)).

No system bus is reachable: DBUS_SYSTEM_BUS_ADDRESS names a socket that
does not exist (dbus_next reads the variable for the system bus), so a
daemon whose imports worked ends in main() at its connect.
"""

import os
import shlex
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
UNIT = REPO_ROOT / "security" / "systemd" / "linux-setupd.service"
INSTALLED = "/usr/local/lib/linux-setup"


def _unit_values(key):
    prefix = key + "="
    lines = UNIT.read_text(encoding="utf-8").splitlines()
    return [line[len(prefix):] for line in lines if line.startswith(prefix)]


def _in_tree(value, tree):
    """A path of the installed tree, moved into the temporary tree."""
    if value == INSTALLED or value.startswith(INSTALLED + "/"):
        return str(tree) + value[len(INSTALLED):]
    return value


def _install(tmp_path, leave_out=()):
    tree = tmp_path / "linux-setup"
    shutil.copytree(REPO_ROOT / "backend", tree / "backend",
                    ignore=shutil.ignore_patterns("__pycache__", *leave_out))
    return tree


def _start_as_the_unit_does(tree, tmp_path):
    (exec_start,) = _unit_values("ExecStart")
    argv = shlex.split(exec_start)
    argv = [sys.executable] + [_in_tree(arg, tree) for arg in argv[1:]]
    working_dirs = _unit_values("WorkingDirectory")
    cwd = _in_tree(working_dirs[0], tree) if working_dirs else "/"
    env = dict(os.environ)
    env["DBUS_SYSTEM_BUS_ADDRESS"] = f"unix:path={tmp_path / 'no-bus-socket'}"
    for name in ("PYTHONPATH", "PYTHONSAFEPATH"):
        env.pop(name, None)
    return subprocess.run(argv, cwd=cwd, env=env, capture_output=True, text=True, timeout=60)


def _how_far(proc):
    """Where the start ended: "import" when an import failed, "main" when
    main() ran into the missing bus, otherwise what happened."""
    if "ModuleNotFoundError" in proc.stderr or "ImportError" in proc.stderr:
        return "import"
    if proc.returncode != 0 and ", in main" in proc.stderr and "FileNotFoundError" in proc.stderr:
        return "main"
    return f"unexpected (rc={proc.returncode}): {proc.stderr[-2000:]}"


@pytest.mark.parametrize(
    "leave_out, expected",
    [
        ((), "main"),
        # The negative case: a tree the daemon cannot import from is seen.
        (("auth.py",), "import"),
    ],
    ids=["installed-tree", "tree-without-auth"],
)
def test_the_units_command_gets_the_daemon_past_its_imports(tmp_path, leave_out, expected):
    proc = _start_as_the_unit_does(_install(tmp_path, leave_out), tmp_path)
    assert _how_far(proc) == expected, proc.stderr
