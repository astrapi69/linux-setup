"""The project's version stands in two places that are edited by hand:
pyproject.toml (what the package says) and the daemon's VERSION (what the
D-Bus method Version answers). Nothing derives the one from the other, so
this test binds them, and binds the changelog to them: a release that
moves only one of the three fails here.

The daemon is read as text, not imported, so the test needs no dbus-next.
"""

import ast
import re
import tomllib
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
DAEMON = REPO_ROOT / "backend" / "linux_setupd.py"


def project_version():
    data = tomllib.loads((REPO_ROOT / "pyproject.toml").read_text(encoding="utf-8"))
    return data["tool"]["poetry"]["version"]


def daemon_tree():
    return ast.parse(DAEMON.read_text(encoding="utf-8"), filename=str(DAEMON))


def daemon_version():
    """The value of the module's VERSION, which must be assigned exactly
    once, at the top level, as a string literal."""
    values = [
        node.value
        for node in daemon_tree().body
        if isinstance(node, ast.Assign)
        and any(isinstance(t, ast.Name) and t.id == "VERSION" for t in node.targets)
    ]
    assert len(values) == 1, f"VERSION is assigned {len(values)} times at the top level"
    assert isinstance(values[0], ast.Constant) and isinstance(values[0].value, str)
    return values[0].value


def test_the_version_has_the_form_of_a_release():
    assert re.fullmatch(r"\d+\.\d+\.\d+", project_version())


def test_the_daemon_has_the_project_version():
    assert daemon_version() == project_version()


def test_the_version_method_answers_with_the_version_constant():
    """Version returns the name VERSION and nothing of its own, so the
    constant is what a client is told."""
    methods = [
        node
        for cls in daemon_tree().body
        if isinstance(cls, ast.ClassDef)
        for node in cls.body
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name == "Version"
    ]
    assert len(methods) == 1
    returns = [node for node in ast.walk(methods[0]) if isinstance(node, ast.Return)]
    assert len(returns) == 1
    assert isinstance(returns[0].value, ast.Name) and returns[0].value.id == "VERSION"


def test_the_changelog_has_one_entry_for_the_version():
    """Exactly one heading of the changelog names the version: none means
    the release has no entry, two mean a draft was left beside it."""
    headings = [
        line
        for line in (REPO_ROOT / "CHANGELOG.md").read_text(encoding="utf-8").splitlines()
        if line.startswith(f"## [{project_version()}]")
    ]
    assert len(headings) == 1, headings
