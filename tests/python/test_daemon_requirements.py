"""packaging/daemon-requirements.txt: what harden installs into the daemon venv.

The file names dbus-next in one version, with the sha256 of its wheel and of
its sdist, so that pip in hash-checking mode (--require-hashes) takes only
those files. The two tests that reach PyPI run on the CI runner only.
"""

import json
import os
import re
import subprocess
import sys
import urllib.request
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
REQS = REPO_ROOT / "packaging" / "daemon-requirements.txt"
PINNED = "dbus-next==0.2.3"

on_ci = pytest.mark.skipif(
    not os.environ.get("GITHUB_ACTIONS"), reason="reaches PyPI, only on the CI runner"
)


def _requirements():
    """The file's requirements, each as its tokens, continuation lines joined."""
    logical, current = [], ""
    for line in REQS.read_text(encoding="utf-8").splitlines():
        if line.lstrip().startswith("#"):
            continue
        if line.endswith("\\"):
            current += line[:-1] + " "
            continue
        current += line
        if current.strip():
            logical.append(current.split())
        current = ""
    return logical


def _hashes():
    return [token.split(":", 1)[1] for token in _requirements()[0][1:]]


def test_one_requirement_in_one_version_with_two_sha256_hashes():
    reqs = _requirements()
    assert len(reqs) == 1
    assert reqs[0][0] == PINNED
    options = reqs[0][1:]
    assert len(options) == 2
    for option in options:
        assert re.fullmatch(r"--hash=sha256:[0-9a-f]{64}", option)
    assert len(set(options)) == 2


@on_ci
def test_the_hashes_are_pypis_for_the_wheel_and_the_sdist():
    name, version = PINNED.split("==")
    url = f"https://pypi.org/pypi/{name}/{version}/json"
    with urllib.request.urlopen(url, timeout=30) as response:
        release = json.load(response)
    published = {
        entry["packagetype"]: entry["digests"]["sha256"] for entry in release["urls"]
    }
    assert set(published) == {"bdist_wheel", "sdist"}
    assert sorted(_hashes()) == sorted(published.values())


@on_ci
def test_pip_installs_the_pinned_version_with_its_hash_check(tmp_path):
    venv = tmp_path / "venv"
    subprocess.run([sys.executable, "-m", "venv", str(venv)], check=True)
    subprocess.run(
        [
            str(venv / "bin" / "pip"),
            "install",
            "--quiet",
            "--require-hashes",
            "--no-deps",
            "-r",
            str(REQS),
        ],
        check=True,
    )
    shown = subprocess.run(
        [
            str(venv / "bin" / "python"),
            "-c",
            "import dbus_next, importlib.metadata as m; print(m.version('dbus-next'))",
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    assert shown.stdout.strip() == PINNED.split("==")[1]
