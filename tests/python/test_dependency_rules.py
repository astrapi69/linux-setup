"""Which module may import which (issue #146).

backend/ and gui/ are layered. Every module of the two packages has a
layer, and a layer imports only the layers below it:

- core: the model (findings, plan, fixes, settings) and the texts. The
  standard library and core only; no open(), no subprocess, no
  os.environ, so it stays plain data and pure functions.
- validation: checks documents against the model; core and the standard
  library only.
- storage: persistence; core, validation.
- services: runs the scripts; core, storage, validation.
- interfaces (the daemon, the CLI) and auth: services, core, storage,
  validation, auth; never gui.
- gui-logic (the Qt-free GUI modules): core and each other, and no Qt.
- gui-adapter (gui/backend_client.py): core and gui-logic, and from
  storage only the user settings store.
- gui-widgets: the GUI modules only, nothing from backend.

The checker reads the sources with ast, nested imports included, and
resolves relative imports against the module's package.
"""

import ast
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
FIRST_PARTY = ("backend", "gui")

# Module or package -> layer. A module below a listed package has the
# package's layer. backend/settings.py and backend/linux_setup_backend.py
# are the storage and the services of today.
LAYERS = {
    "backend.core": "core",
    "backend.validation": "validation",
    "backend.storage": "storage",
    "backend.settings": "storage",
    "backend.services": "services",
    "backend.linux_setup_backend": "services",
    "backend.auth": "auth",
    "backend.linux_setupd": "interfaces",
    "backend.linux_setup_cli": "interfaces",
    "gui.consent": "gui-logic",
    "gui.findings_logic": "gui-logic",
    "gui.settings_logic": "gui-logic",
    "gui.backend_client": "gui-adapter",
    "gui.app": "gui-widgets",
    "gui.main_window": "gui-widgets",
    "gui.settings_dialog": "gui-widgets",
}

ALLOWED = {
    "core": {"core"},
    "validation": {"core", "validation"},
    "storage": {"core", "validation", "storage"},
    "services": {"core", "validation", "storage", "services"},
    "auth": {"core", "validation", "storage", "services", "auth"},
    "interfaces": {"core", "validation", "storage", "services", "auth"},
    "gui-logic": {"core", "gui-logic"},
    "gui-adapter": {"core", "gui-logic"},
    "gui-widgets": {"gui-logic", "gui-adapter", "gui-widgets"},
}

QT = ("PySide6", "qasync")

# PIN: the CLI takes its plan, outcome and fix texts from the GUI's consent
# module (issue #146 moves them to backend/core).
# PIN: the main window and the settings dialog read the settings store
# directly (issue #146 moves that behind gui/backend_client.py).
VIOLATIONS_TODAY = {
    "backend/linux_setup_cli.py imports gui.consent (interfaces -> gui-logic)",
    "gui/main_window.py imports backend.settings (gui-widgets -> storage)",
    "gui/settings_dialog.py imports backend.settings (gui-widgets -> storage)",
}


def _layer_of(name):
    """(listed module, layer) for a first-party module name, else None."""
    for listed, layer in LAYERS.items():
        if name == listed or name.startswith(listed + "."):
            return listed, layer
    return None


def _module_of(rel_path):
    parts = list(Path(rel_path).with_suffix("").parts)
    if parts[-1] == "__init__":
        parts.pop()
    return ".".join(parts)


def _imported_names(rel_path, tree):
    """Every module name the source imports; for `from X import y` the name
    X.y, which is the module y when y is one and X's layer otherwise."""
    module = _module_of(rel_path)
    is_package = Path(rel_path).name == "__init__.py"
    package = module if is_package else module.rpartition(".")[0]
    names = []
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            names.extend(alias.name for alias in node.names)
        elif isinstance(node, ast.ImportFrom):
            if node.level:
                base = package.split(".")
                base = base[: len(base) - (node.level - 1)]
                target = ".".join(base + ([node.module] if node.module else []))
            else:
                target = node.module
            names.extend(f"{target}.{alias.name}" for alias in node.names)
    return names


def _core_purity(rel_path, tree):
    found = []
    for node in ast.walk(tree):
        if isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == "open":
            found.append(f"{rel_path} calls open() (core)")
        if (isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name)
                and node.value.id == "os" and node.attr in ("environ", "getenv")):
            found.append(f"{rel_path} reads os.{node.attr} (core)")
        if (isinstance(node, ast.ImportFrom) and node.module == "os"
                and any(alias.name in ("environ", "getenv") for alias in node.names)):
            found.append(f"{rel_path} imports os.environ (core)")
    return found


def _violations_of(rel_path, source):
    module = _module_of(rel_path)
    if module in FIRST_PARTY:
        return []
    placed = _layer_of(module)
    if placed is None:
        return [f"{rel_path} has no layer"]
    layer = placed[1]
    tree = ast.parse(source, filename=rel_path)
    found = _core_purity(rel_path, tree) if layer == "core" else []
    for name in _imported_names(rel_path, tree):
        top = name.split(".")[0]
        if top in FIRST_PARTY:
            if name.rsplit(".", 1)[0] in FIRST_PARTY and _layer_of(name) is None:
                continue  # a name from the package itself, e.g. `from backend import x`
            target = _layer_of(name)
            if target is None:
                found.append(f"{rel_path} imports {name}, which has no layer")
                continue
            listed, other = target
            if other in ALLOWED[layer]:
                continue
            if layer == "gui-adapter" and other == "storage" and name.endswith(".user_store"):
                continue
            found.append(f"{rel_path} imports {listed} ({layer} -> {other})")
        elif top in sys.stdlib_module_names:
            if layer == "core" and top == "subprocess":
                found.append(f"{rel_path} imports subprocess (core)")
        elif layer in ("core", "validation"):
            found.append(f"{rel_path} imports {top} (third-party in {layer})")
        elif layer == "gui-logic" and top in QT:
            found.append(f"{rel_path} imports {top} (Qt in gui-logic)")
    return found


def _violations():
    found = []
    for package in FIRST_PARTY:
        for path in sorted((REPO_ROOT / package).rglob("*.py")):
            rel = path.relative_to(REPO_ROOT).as_posix()
            found.extend(_violations_of(rel, path.read_text(encoding="utf-8")))
    return found


def test_backend_and_gui_keep_the_dependency_rules():
    # One line per imported name: `from X import a, b` breaks a rule once
    # for each name, so the lines are compared as a set.
    assert set(_violations()) == VIOLATIONS_TODAY


# --- the checker itself -------------------------------------------------------

def test_checker_resolves_relative_and_nested_imports():
    source = (
        "from . import consent\n"
        "def later():\n"
        "    from backend import settings\n"
        "    from .backend_client import BackendClient\n"
    )
    assert _violations_of("gui/main_window.py", source) == [
        "gui/main_window.py imports backend.settings (gui-widgets -> storage)",
    ]


def test_checker_keeps_core_pure():
    source = (
        "import os\n"
        "import subprocess\n"
        "from backend.validation import findings\n"
        "def read():\n"
        "    return open('x').read() + os.environ['HOME']\n"
    )
    assert sorted(_violations_of("backend/core/model.py", source)) == sorted([
        "backend/core/model.py calls open() (core)",
        "backend/core/model.py reads os.environ (core)",
        "backend/core/model.py imports subprocess (core)",
        "backend/core/model.py imports backend.validation (core -> validation)",
    ])


def test_checker_keeps_qt_out_of_the_gui_logic():
    assert _violations_of("gui/consent.py", "from PySide6 import QtWidgets\n") == [
        "gui/consent.py imports PySide6 (Qt in gui-logic)",
    ]


def test_checker_lets_the_adapter_take_only_the_user_settings_store():
    assert _violations_of("gui/backend_client.py", "from backend.settings import user_store\n") == []
    assert _violations_of("gui/backend_client.py", "from backend.settings import system_store\n") == [
        "gui/backend_client.py imports backend.settings (gui-adapter -> storage)",
    ]


def test_checker_names_a_module_without_a_layer():
    assert _violations_of("backend/extra.py", "") == ["backend/extra.py has no layer"]
