"""The capability matrix has no gap in its CLI and TUI columns (roadmap #79).

Goal 3 of the roadmap: every capability reachable via GUI, CLI and TUI.
The exit criterion of Phase 4: the capability matrix in
docs/wiki/CLI-&-Script-Reference.md has no gaps. These tests read the
matrix and fail when a cell of the CLI or the TUI column says there is no
entry (a dash, "none", "CLI only", "via the CLI"), when a cell of the CLI
column names a script instead of a subcommand ("via check-aide.sh"), and
when a cell does not start with a subcommand of the CLI's parser or an
entry of the TUI's main menu, so that the criterion cannot slip again
unseen.
"""

import ast
import re
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
PAGE = REPO_ROOT / "docs" / "wiki" / "CLI-&-Script-Reference.md"
TUI = REPO_ROOT / "scripts" / "linux-setup-ui.sh"
CLI = REPO_ROOT / "backend" / "linux_setup_cli.py"

# The capabilities of the matrix (issue #78).
CAPABILITIES = [
    "Audit",
    "Preview / plan",
    "Harden",
    "Targeted fix",
    "Process check",
    "AIDE check",
    "Compliance scan",
    "Rollback",
    "Profile",
    "Settings",
    "Latest report",
]

# A cell that says there is no entry: a dash (em-dash, en-dash or hyphen)
# at its start, alone or before an explanation, "none" or "n/a" at its
# start, or a note that only the CLI reaches it.
NO_ENTRY = re.compile(
    r"^(?:[\u2014\u2013-](?:\s|\(|$)|none\b|n/a\b)|\bCLI only\b|\bvia (?:the )?CLI\b",
    re.IGNORECASE,
)

# A cell of the CLI column that names a script the user runs instead of a
# subcommand ("via `check-aide.sh`").
VIA = re.compile(r"^via\b", re.IGNORECASE)

# The first word of a cell, in backticks or not: the subcommand or the entry.
FIRST_WORD = re.compile(r"`?([a-z][a-z-]*)")


def matrix():
    """{capability: {column: cell}} of the capability matrix."""
    text = PAGE.read_text(encoding="utf-8")
    assert "## Capability matrix" in text
    section = text.split("## Capability matrix", 1)[1].split("\n## ", 1)[0]
    rows = [line.strip() for line in section.splitlines() if line.strip().startswith("|")]
    cells = [[cell.strip() for cell in row.strip("|").split("|")] for row in rows]
    header, separator, body = cells[0], cells[1], cells[2:]
    assert all(set(cell) <= set("-: ") for cell in separator), separator
    table = {}
    for row in body:
        assert len(row) == len(header), row
        table[row[0]] = dict(zip(header, row))
    return table


def cli_column(table):
    """The name of the CLI column: the header that starts with CLI."""
    names = {name for row in table.values() for name in row if name.startswith("CLI")}
    assert len(names) == 1, names
    return names.pop()


def main_menu_entries():
    """The tags of the TUI's main menu."""
    text = TUI.read_text(encoding="utf-8")
    block = re.search(r'--menu "Select an action:".*?3>&1 1>&2 2>&3', text, re.S)
    assert block, "no main menu in scripts/linux-setup-ui.sh"
    return set(re.findall(r'^\s+"([a-z][a-z-]*)"\s+"', block.group(0), re.M))


def cli_subcommands(source=None):
    """The subcommands of the CLI's parser: the names of its add_parser
    calls, read from the source without importing it."""
    tree = ast.parse(CLI.read_text(encoding="utf-8") if source is None else source)
    return {
        node.args[0].value
        for node in ast.walk(tree)
        if isinstance(node, ast.Call)
        and isinstance(node.func, ast.Attribute)
        and node.func.attr == "add_parser"
        and node.args
        and isinstance(node.args[0], ast.Constant)
        and isinstance(node.args[0].value, str)
    }


def says_no_entry(cell):
    return not cell or bool(NO_ENTRY.search(cell))


def names_no_subcommand(cell, subcommands):
    first = FIRST_WORD.match(cell)
    return bool(VIA.match(cell)) or first is None or first.group(1) not in subcommands


def test_the_matrix_has_every_capability_a_cli_and_a_tui_column():
    table = matrix()
    assert list(table) == CAPABILITIES
    assert all("TUI" in row for row in table.values())
    assert cli_column(table)


def test_no_cell_of_the_tui_column_says_there_is_no_entry():
    gaps = {
        capability: row["TUI"]
        for capability, row in matrix().items()
        if says_no_entry(row["TUI"])
    }
    assert gaps == {}


def test_each_cell_of_the_tui_column_starts_with_an_entry_of_the_main_menu():
    entries = main_menu_entries()
    # The search below passes on an empty menu without looking at anything.
    assert {"verify", "install", "processes", "compliance", "rollback"} <= entries
    unnamed = {}
    for capability, row in matrix().items():
        first = re.match(r"[a-z][a-z-]*", row["TUI"])
        if first is None or first.group(0) not in entries:
            unnamed[capability] = row["TUI"]
    assert unnamed == {}


def test_no_cell_of_the_cli_column_says_there_is_no_entry_or_names_a_script():
    table = matrix()
    column = cli_column(table)
    gaps = {
        capability: row[column]
        for capability, row in table.items()
        if says_no_entry(row[column]) or VIA.match(row[column])
    }
    assert gaps == {}


def test_each_cell_of_the_cli_column_starts_with_a_subcommand_of_the_parser():
    subcommands = cli_subcommands()
    # The search below passes on an empty parser without looking at anything.
    assert {"audit", "harden", "fix", "plan", "config"} <= subcommands
    table = matrix()
    column = cli_column(table)
    unnamed = {
        capability: row[column]
        for capability, row in table.items()
        if names_no_subcommand(row[column], subcommands)
    }
    assert unnamed == {}


def test_the_rule_finds_the_cells_that_say_there_is_no_entry():
    # The cells of the TUI column before the TUI reached every capability.
    for cell in ("\u2014", "\u2014 (read-only, CLI)", "\u2014 (weekly timer)", "none; apply installs",
                 "-", "n/a", "restore via the CLI", "CLI only", ""):
        assert says_no_entry(cell), cell
    for cell in ("plan: the CLI's `plan`", "rollback: the list, as root", "audit-quick (`--quick`)",
                 "settings: the CLI's `config list`", "`aide [--json]`"):
        assert not says_no_entry(cell), cell


def test_the_rule_finds_the_cli_cells_that_name_no_subcommand_of_the_parser():
    subcommands = cli_subcommands("sub.add_parser('aide'); r = sub.add_parser(\"rollback\")\n"
                                  "sub.add_argument('--json'); p.add_parser(name)\n")
    assert subcommands == {"aide", "rollback"}
    # The cell of the AIDE check before the CLI had its subcommand, a script
    # named in its place, and a word that is no subcommand.
    for cell in ("via `check-aide.sh`", "Via check-aide.sh", "`check-aide.sh`", "check-aide.sh",
                 "`verify`", "\u2014", ""):
        assert names_no_subcommand(cell, subcommands), cell
    for cell in ("`aide [--json]`", "`rollback list / restore`", "aide", "`rollback`: the list"):
        assert not names_no_subcommand(cell, subcommands), cell
