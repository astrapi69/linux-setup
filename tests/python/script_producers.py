"""Run the report writers of the scripts as they are (issue #146).

The check scripts and the plan mode of provision-security.sh hand their
results to an embedded python program (a heredoc `python3 - ... <<'PY'`)
that writes the JSON document. The model tests run that very program on
inputs of their own, so they check the shape the scripts write today, not
a copy of it.
"""

import json
import re
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = REPO_ROOT / "scripts"

_HEREDOC = re.compile(r"python3 (?:-I )?- [^\n]*<<'PY'\n(.*?)\nPY\n", re.S)


def script_text(name):
    return (SCRIPTS / name).read_text(encoding="utf-8")


def heredoc(name):
    """The python program the script feeds to python3 on standard input;
    every script here has exactly one."""
    programs = _HEREDOC.findall(script_text(name))
    assert len(programs) == 1, f"{name}: {len(programs)} python heredocs"
    return programs[0]


def run_writer(name, out_path, *args):
    """Run the script's writer with the script's arguments after the output
    path, and return the JSON document it wrote."""
    subprocess.run([sys.executable, "-I", "-", str(out_path), *map(str, args)],
                   input=heredoc(name), text=True, check=True, timeout=60)
    return json.loads(Path(out_path).read_text(encoding="utf-8"))
