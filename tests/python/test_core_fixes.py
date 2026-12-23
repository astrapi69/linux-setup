"""The fix catalog is the one place for the fixes (issue #146).

backend/core/fixes.py names every fix, what it does and whether it backs
up a file first. These tests bind it to the fix handler of
provision-security.sh (its case "$TARGET"), to the wiki's list of fixable
findings and to the GUI, which only reads it.
"""

import re

from backend.core.fixes import FIXES, UNKNOWN_FIX_DESCRIPTION
from backend.core.texts import format_fix_plan
from gui import consent, findings_logic
from script_producers import REPO_ROOT, script_text

PROVISION = script_text("provision-security.sh")
WIKI = (REPO_ROOT / "docs" / "wiki" / "CLI-&-Script-Reference.md").read_text(encoding="utf-8")


def _handler_branches():
    """Branch label -> body of the case "$TARGET" in the fix handler."""
    block = re.search(r'^  case "\$TARGET" in\n(.*?)^  esac$', PROVISION, re.S | re.M)
    assert block, 'no case "$TARGET" in scripts/provision-security.sh'
    branches = re.findall(r"^    (\S+)\)\n(.*?)^      ;;$", block.group(1), re.S | re.M)
    return dict(branches)


def test_the_catalog_has_exactly_the_fixes_the_handler_implements():
    branches = _handler_branches()
    assert "*" in branches, "the handler reports an unknown id"
    assert set(FIXES) == set(branches) - {"*"}


def test_the_catalog_says_backup_exactly_where_the_handler_makes_one():
    branches = _handler_branches()
    for fix_id, fix in FIXES.items():
        assert fix["backup"] is ("backup_config" in branches[fix_id]), fix_id


def test_each_description_promises_a_backup_exactly_where_the_catalog_has_one():
    for fix_id, fix in FIXES.items():
        text = fix["description"].lower()
        promises = "backup" in text and "no backup" not in text
        assert promises is fix["backup"], fix_id


def test_the_wiki_lists_exactly_the_fixable_findings_of_the_catalog():
    section = WIKI.split("## Fixable findings", 1)[1].split("\n## ", 1)[0]
    assert set(re.findall(r"^- `([^`]+)`", section, re.M)) == set(FIXES)


def test_the_gui_reads_the_fixes_from_the_catalog():
    assert findings_logic.FIXABLE_IDS == set(FIXES)
    assert consent.FIX_DESCRIPTIONS == {i: f["description"] for i, f in FIXES.items()}


def test_the_consent_text_of_a_fix_is_its_description():
    for fix_id, fix in FIXES.items():
        assert fix["description"] in format_fix_plan(fix_id)
    assert UNKNOWN_FIX_DESCRIPTION in format_fix_plan("some.unknown_fix")
