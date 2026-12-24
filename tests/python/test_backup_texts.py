"""What the Backups dialog says when there is no backup yet.

harden copies a file to /var/backups/linux-setup/ before it changes it, and
so do the fixes whose catalog entry has "backup": True
(backend/core/fixes.py) and the installers that call a backup function of
scripts/common.sh.
"""

import ast
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def _choose_backup_source():
    path = REPO_ROOT / "gui" / "main_window.py"
    text = path.read_text(encoding="utf-8")
    tree = ast.parse(text)
    (node,) = [n for n in ast.walk(tree)
               if isinstance(n, ast.FunctionDef) and n.name == "_choose_backup"]
    return ast.get_source_segment(text, node)


# PIN: the text is written out by hand and names harden and the SSH fix
# only, not the firewall fix or the installers that back up too.
def test_the_empty_text_names_harden_and_the_ssh_fix_only():
    source = _choose_backup_source()
    assert "No config backups yet." in source
    assert "Before harden changes the content of a file listed on the" in source
    assert "The SSH fix does the same for" in source
    assert "firewall" not in source
    assert "install-" not in source
