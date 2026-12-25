"""The supported Python range stands in pyproject.toml, and the README and
CONTRIBUTING.md repeat it for readers. The lock file is resolved for the
range of pyproject.toml. This test binds the four, so that a change of the
range that misses one of them fails here.
"""

import re
import tomllib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def python_range():
    """(lower, upper) of pyproject's python constraint, which has the form
    ">=X.Y,<A.B"."""
    data = tomllib.loads((REPO_ROOT / "pyproject.toml").read_text(encoding="utf-8"))
    constraint = data["tool"]["poetry"]["dependencies"]["python"]
    match = re.fullmatch(r">=(\d+\.\d+),<(\d+\.\d+)", constraint)
    assert match, constraint
    return match.group(1), match.group(2)


def test_the_readme_names_the_range():
    lower, upper = python_range()
    readme = (REPO_ROOT / "README.md").read_text(encoding="utf-8")
    assert f"Requires **Python \u2265{lower}, <{upper}**" in readme


def test_contributing_names_the_lower_bound():
    lower, _ = python_range()
    text = (REPO_ROOT / "CONTRIBUTING.md").read_text(encoding="utf-8")
    assert f"compatible with Python {lower}+." in text


def test_the_lock_file_is_resolved_for_the_range():
    lower, upper = python_range()
    lock = tomllib.loads((REPO_ROOT / "poetry.lock").read_text(encoding="utf-8"))
    assert lock["metadata"]["python-versions"] == f">={lower},<{upper}"


def test_every_locked_package_installs_on_the_lower_bound():
    """No package of the lock asks for a newer Python than the range's lower
    bound, unless a marker keeps it to newer Pythons."""
    lower, _ = python_range()
    lower_tuple = tuple(int(part) for part in lower.split("."))
    lock = tomllib.loads((REPO_ROOT / "poetry.lock").read_text(encoding="utf-8"))
    too_new = []
    for package in lock["package"]:
        if "markers" in package:
            continue
        for bound in re.findall(r">=\s*(\d+(?:\.\d+)*)", package["python-versions"]):
            if tuple(int(part) for part in bound.split("."))[:2] > lower_tuple:
                too_new.append((package["name"], package["python-versions"]))
    assert not too_new, too_new
